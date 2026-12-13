///|
test "Int128Type and 128-bit integer constants construct and format cleanly" {
  let ctx = @IR.Context::new()
  let i128_ty = ctx.getInt128Ty()
  assert_eq(i128_ty.getBitWidth(), 128)
  inspect(i128_ty, content="i128")
  assert_true(i128_ty.isIntOrPtrTy())
  assert_true(i128_ty.isIntOrIntVectorTy())
  assert_true(i128_ty.isSingleValueType())
  assert_true(i128_ty.isFirstClassType())
  assert_true(i128_ty.isSized())

  let c64 = ctx.getConstInt128(64L)
  let cneg1 = ctx.getConstInt128(-1L)
  let cu64 = ctx.getConstUInt128(64UL)
  let c_two64 = ctx.getConstUInt128(0UL, high=1UL)
  let c_max = ctx.getConstUInt128(
    0xFFFF_FFFF_FFFF_FFFFUL,
    high=0xFFFF_FFFF_FFFF_FFFFUL,
  )
  inspect(c64, content="i128 64")
  inspect(cneg1, content="i128 -1")
  inspect(cu64, content="i128 64")
  inspect(c_two64, content="i128 18446744073709551616")
  inspect(c_max, content="i128 -1")
  assert_eq(c64.getValueAsInt64(), 64L)
  assert_eq(cneg1.getValueAsInt64(), -1L)
  assert_eq(cu64.getValueAsUInt64(), 64UL)
  assert_true(c_two64.getType().asTypeEnum() is Int128Type(_))
}

///|
fn build_i128_arithmetic_module(
  ctx : @IR.Context,
  mod_name : String,
) -> @IR.Module raise {
  let mod = ctx.addModule(mod_name)
  let i64_ty = ctx.getInt64Ty()
  let i128_ty = ctx.getInt128Ty()
  let builder = ctx.createBuilder()

  // Unsigned 64x64 -> 128 widening multiply: (lo, hi) via zext, mul, lshr 64, trunc.
  for (fn_name, take_high) in [("umul128_lo", false), ("umul128_hi", true)] {
    let f = mod.addFunction(
      ctx.getFunctionType(i64_ty, [i64_ty, i64_ty]),
      fn_name,
    )
    guard f.getArgs() is [a, b] else { fail("missing args") }
    builder.setInsertPoint(f.addBasicBlock(name="entry"))
    let a128 = builder.createZExt(a, i128_ty, name="a128")
    let b128 = builder.createZExt(b, i128_ty, name="b128")
    let prod = builder.createMul(a128, b128, name="prod")
    let part : &@IR.Value = if take_high {
      builder.createLShr(prod, ctx.getConstInt128(64L), name="hi")
    } else {
      prod
    }
    builder.createRet(builder.createTrunc(part, i64_ty, name="res")) |> ignore
  }

  // Signed 64x64 -> 128 widening multiply: sext, mul, lshr 64, trunc.
  for (fn_name, take_high) in [("smul128_lo", false), ("smul128_hi", true)] {
    let f = mod.addFunction(
      ctx.getFunctionType(i64_ty, [i64_ty, i64_ty]),
      fn_name,
    )
    guard f.getArgs() is [a, b] else { fail("missing args") }
    builder.setInsertPoint(f.addBasicBlock(name="entry"))
    let a128 = builder.createSExt(a, i128_ty)
    let b128 = builder.createSExt(b, i128_ty)
    let prod = builder.createMul(a128, b128)
    let part : &@IR.Value = if take_high {
      builder.createLShr(prod, ctx.getConstInt128(64L))
    } else {
      prod
    }
    builder.createRet(builder.createTrunc(part, i64_ty)) |> ignore
  }

  // Carrying unsigned 64-bit add: (a + b + carry) via i128 add + lshr 64 + trunc.
  for (fn_name, take_carry) in [("cadd64_sum", false), ("cadd64_carry", true)] {
    let f = mod.addFunction(
      ctx.getFunctionType(i64_ty, [i64_ty, i64_ty, i64_ty]),
      fn_name,
    )
    guard f.getArgs() is [a, b, c] else { fail("missing args") }
    builder.setInsertPoint(f.addBasicBlock(name="entry"))
    let sum1 = builder.createAdd(
      builder.createZExt(a, i128_ty),
      builder.createZExt(b, i128_ty),
    )
    let sum2 = builder.createAdd(sum1, builder.createZExt(c, i128_ty))
    let part : &@IR.Value = if take_carry {
      builder.createLShr(sum2, ctx.getConstInt128(64L))
    } else {
      sum2
    }
    builder.createRet(builder.createTrunc(part, i64_ty)) |> ignore
  }

  // Also test i128 overflow + funnel-shift + bit-count declarations in the same module.
  for
    name in [
      "llvm.sadd.with.overflow", "llvm.ssub.with.overflow", "llvm.smul.with.overflow",
      "llvm.uadd.with.overflow", "llvm.usub.with.overflow", "llvm.umul.with.overflow",
    ] {
    let intrinsic = mod.getIntrinsicDeclaration(name, [i128_ty])
    assert_eq(intrinsic.getValueName(), Some(name + ".i128"))
  }
  let uadd128 = mod.getIntrinsicDeclaration("llvm.uadd.with.overflow", [i128_ty])
  let f_ovf = mod.addFunction(
    ctx.getFunctionType(i64_ty, [i64_ty, i64_ty]),
    "uadd128_high_overflow",
  )
  guard f_ovf.getArgs() is [hi_a, hi_b] else { fail("missing args") }
  builder.setInsertPoint(f_ovf.addBasicBlock(name="entry"))
  let lhs = builder.createShl(
    builder.createZExt(hi_a, i128_ty),
    ctx.getConstInt128(64L),
  )
  let rhs = builder.createShl(
    builder.createZExt(hi_b, i128_ty),
    ctx.getConstInt128(64L),
  )
  let pair = builder.createCall(uadd128, [lhs, rhs])
  let ovf = builder.createExtractValue(pair, 1)
  builder.createRet(builder.createZExt(ovf, i64_ty)) |> ignore

  mod
}

///|
fn assert_i128_jit_results(mod : @IR.Module) -> Unit raise {
  let jit = @JIT.LLJIT::host()
  jit.addModule(mod)

  let umul_lo : FuncRef[(UInt64, UInt64) -> UInt64] = jit
    .lookup("umul128_lo")
    .unsafeToFuncRef()
  let umul_hi : FuncRef[(UInt64, UInt64) -> UInt64] = jit
    .lookup("umul128_hi")
    .unsafeToFuncRef()
  let max_u64 = 0xFFFF_FFFF_FFFF_FFFFUL
  // (2^64 - 1)^2 = (2^64 - 2) * 2^64 + 1
  assert_eq(umul_lo(max_u64, max_u64), 1UL)
  assert_eq(umul_hi(max_u64, max_u64), max_u64 - 1UL)
  assert_eq(umul_lo(0x1_0000_0000UL, 0x1_0000_0000UL), 0UL)
  assert_eq(umul_hi(0x1_0000_0000UL, 0x1_0000_0000UL), 1UL)

  let smul_lo : FuncRef[(Int64, Int64) -> Int64] = jit
    .lookup("smul128_lo")
    .unsafeToFuncRef()
  let smul_hi : FuncRef[(Int64, Int64) -> Int64] = jit
    .lookup("smul128_hi")
    .unsafeToFuncRef()
  assert_eq(smul_lo(-2L, 3L), -6L)
  assert_eq(smul_hi(-2L, 3L), -1L)
  assert_eq(smul_lo(-9223372036854775808L, -1L), -9223372036854775808L)
  assert_eq(smul_hi(-9223372036854775808L, -1L), 0L)

  let cadd_sum : FuncRef[(UInt64, UInt64, UInt64) -> UInt64] = jit
    .lookup("cadd64_sum")
    .unsafeToFuncRef()
  let cadd_carry : FuncRef[(UInt64, UInt64, UInt64) -> UInt64] = jit
    .lookup("cadd64_carry")
    .unsafeToFuncRef()
  assert_eq(cadd_sum(max_u64, max_u64, 1UL), max_u64)
  assert_eq(cadd_carry(max_u64, max_u64, 1UL), 1UL)
  assert_eq(cadd_sum(10UL, 20UL, 0UL), 30UL)
  assert_eq(cadd_carry(10UL, 20UL, 0UL), 0UL)

  let uadd128_ovf : FuncRef[(UInt64, UInt64) -> UInt64] = jit
    .lookup("uadd128_high_overflow")
    .unsafeToFuncRef()
  assert_eq(uadd128_ovf(max_u64, 0UL), 0UL)
  assert_eq(uadd128_ovf(max_u64, 1UL), 1UL)
  jit.close()
}

///|
test "i128 widening arithmetic and overflow intrinsics verify optimize emit native object and execute in LLJIT" {
  let ctx = @IR.Context::new()
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())

  let unopt = build_i128_arithmetic_module(ctx, "i128_arith_unopt")
  machine.configureModule(unopt)
  unopt.verify()
  machine.emitObjectToFile(unopt, "/tmp/llvm-mbt-i128-unopt-test.o")

  let optimized = unopt.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()
  machine.emitObjectToFile(optimized, "/tmp/llvm-mbt-i128-o2-test.o")

  assert_i128_jit_results(unopt)
  assert_i128_jit_results(optimized)
}
