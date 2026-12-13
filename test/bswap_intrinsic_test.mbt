///|
test "llvm.bswap verifies i16 i32 i64 i128 overloads signatures and reuse" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("bswap_intrinsics")
  for
    (ty, suffix) in [
      (ctx.getInt16Ty() as &@IR.Type, "i16"),
      (ctx.getInt32Ty(), "i32"),
      (ctx.getInt64Ty(), "i64"),
      (ctx.getInt128Ty(), "i128"),
    ] {
    let intrinsic = mod.getIntrinsicDeclaration("llvm.bswap", [ty])
    let expected = ctx.getFunctionType(ty, [ty])
    assert_eq(intrinsic.getValueName(), Some("llvm.bswap." + suffix))
    assert_true(intrinsic.getType() == expected)
    guard intrinsic.getArg(0) is Some(arg) else { fail("missing argument") }
    arg.setValueName("src")
    let again = mod.getIntrinsicDeclaration("llvm.bswap", [ty])
    guard again.getArg(0) is Some(same_arg) else { fail("missing argument") }
    assert_eq(same_arg.getValueName(), Some("src"))
    let caller = mod.addFunction(expected, "call_bswap_" + suffix)
    guard caller.getArg(0) is Some(val) else { fail("missing argument") }
    let builder = ctx.createBuilder()
    builder.setInsertPoint(caller.addBasicBlock())
    builder.createRet(builder.createCall(intrinsic, [val])) |> ignore
  }
  inspect(mod.getFunctions().length(), content="8")
  mod.verify()
}

///|
test "llvm.bswap rejects non-even-byte integers non-integers vectors and foreign contexts" {
  let ctx = @IR.Context::new()
  let foreign = @IR.Context::new()
  let mod = ctx.addModule("invalid_bswap")
  for
    types in [
      [],
      [ctx.getInt1Ty() as &@IR.Type],
      [ctx.getInt8Ty()],
      [ctx.getInt32Ty(), ctx.getInt32Ty()],
      [ctx.getFloatTy()],
      [ctx.getDoubleTy()],
      [ctx.getVoidTy()],
      [ctx.getPtrTy()],
      [foreign.getInt32Ty()],
      [foreign.getInt64Ty()],
      [ctx.getFixedVectorType(ctx.getInt32Ty(), 4)],
      [ctx.getScalableVectorType(ctx.getInt16Ty(), 2)],
    ] {
    assert_builder_error(
      () => mod.getIntrinsicDeclaration("llvm.bswap", types),
      e => e is @IR.InValidTypeError(_),
    )
  }
  inspect(mod.getFunctions().length(), content="0")
  mod.verify()
}

///|
test "llvm.bswap collisions check result parameters varargs globals and definitions" {
  let ctx = @IR.Context::new()
  for
    (ty, suffix) in [
      (ctx.getInt16Ty() as &@IR.Type, "i16"),
      (ctx.getInt32Ty(), "i32"),
      (ctx.getInt64Ty(), "i64"),
      (ctx.getInt128Ty(), "i128"),
    ] {
    let overload_name = "llvm.bswap." + suffix
    for
      wrong_type in [
        ctx.getFunctionType(ctx.getVoidTy(), [ty]),
        ctx.getFunctionType(ty, []),
        ctx.getFunctionType(ty, [ty, ty]),
        ctx.getFunctionType(ty, [ctx.getFloatTy()]),
        ctx.getFunctionType(ty, [ty], isVarArg=true),
      ] {
      let mod = ctx.addModule("bswap_conflict_fn")
      mod.addFunction(wrong_type, overload_name) |> ignore
      let before = mod.to_string()
      assert_builder_error(
        () => mod.getIntrinsicDeclaration("llvm.bswap", [ty]),
        e => {
          e is @IR.IntrinsicError::ConflictingDeclaration(n) &&
          n == overload_name
        },
      )
      assert_eq(mod.to_string(), before)
    }
    let globals = ctx.addModule("bswap_conflict_global")
    globals.addGlobalVariable(ty, overload_name) |> ignore
    assert_builder_error(
      () => globals.getIntrinsicDeclaration("llvm.bswap", [ty]),
      e => {
        e is @IR.IntrinsicError::ConflictingDeclaration(n) && n == overload_name
      },
    )
    let definitions = ctx.addModule("bswap_conflict_def")
    let def = definitions.addFunction(
      ctx.getFunctionType(ty, [ty]),
      overload_name,
    )
    def.addBasicBlock() |> ignore
    assert_builder_error(
      () => definitions.getIntrinsicDeclaration("llvm.bswap", [ty]),
      e => {
        e is @IR.IntrinsicError::ConflictingDeclaration(n) && n == overload_name
      },
    )
    let compatible = ctx.addModule("bswap_compatible")
    let existing = compatible.addFunction(
      ctx.getFunctionType(ty, [ty]),
      overload_name,
    )
    guard existing.getArg(0) is Some(arg) else { fail("missing argument") }
    arg.setValueName("existing")
    let intrinsic = compatible.getIntrinsicDeclaration("llvm.bswap", [ty])
    guard intrinsic.getArg(0) is Some(same_arg) else {
      fail("missing argument")
    }
    assert_eq(same_arg.getValueName(), Some("existing"))
    assert_eq(compatible.getFunctions().length(), 1)
    compatible.verify()
  }
}

///|
test "llvm.bswap emits canonical LLVM IR declarations" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("bswap_ir_sigs")
  let bswap16 = mod.getIntrinsicDeclaration("llvm.bswap", [ctx.getInt16Ty()])
  let bswap32 = mod.getIntrinsicDeclaration("llvm.bswap", [ctx.getInt32Ty()])
  let bswap64 = mod.getIntrinsicDeclaration("llvm.bswap", [ctx.getInt64Ty()])
  let bswap128 = mod.getIntrinsicDeclaration("llvm.bswap", [ctx.getInt128Ty()])
  mod.verify()
  inspect(
    bswap16,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i16 @llvm.bswap.i16(i16) #0
      #|
    ),
  )
  inspect(
    bswap32,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i32 @llvm.bswap.i32(i32) #0
      #|
    ),
  )
  inspect(
    bswap64,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i64 @llvm.bswap.i64(i64) #0
      #|
    ),
  )
  inspect(
    bswap128,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i128 @llvm.bswap.i128(i128) #0
      #|
    ),
  )
}

///|
fn build_bswap_exec_module(
  ctx : @IR.Context,
  mod_name : String,
) -> @IR.Module raise {
  let mod = ctx.addModule(mod_name)
  let i64_ty = ctx.getInt64Ty()
  let i128_ty = ctx.getInt128Ty()
  let builder = ctx.createBuilder()

  for
    (ty, suffix) in [
      (ctx.getInt16Ty() as &@IR.IntegerType, "i16"),
      (ctx.getInt32Ty(), "i32"),
      (i64_ty, "i64"),
    ] {
    let intrinsic = mod.getIntrinsicDeclaration("llvm.bswap", [ty])
    let f = mod.addFunction(
      ctx.getFunctionType(i64_ty, [i64_ty]),
      "bswap_" + suffix,
    )
    guard f.getArg(0) is Some(input) else { fail("missing argument") }
    builder.setInsertPoint(f.addBasicBlock(name="entry"))
    let narrowed : &@IR.Value = if ty.getBitWidth() < 64 {
      builder.createTrunc(input, ty)
    } else {
      input
    }
    let swapped = builder.createCall(intrinsic, [narrowed])
    let widened : &@IR.Value = if ty.getBitWidth() < 64 {
      builder.createZExt(swapped, i64_ty)
    } else {
      swapped
    }
    builder.createRet(widened) |> ignore
  }

  // i128 bswap via (lo, hi) -> swapped lo / hi halves.
  let bswap128 = mod.getIntrinsicDeclaration("llvm.bswap", [i128_ty])
  for
    (fn_name, take_high) in [("bswap_i128_lo", false), ("bswap_i128_hi", true)] {
    let f = mod.addFunction(
      ctx.getFunctionType(i64_ty, [i64_ty, i64_ty]),
      fn_name,
    )
    guard f.getArgs() is [lo, hi] else { fail("missing arguments") }
    builder.setInsertPoint(f.addBasicBlock(name="entry"))
    let lo128 = builder.createZExt(lo, i128_ty)
    let hi128 = builder.createShl(
      builder.createZExt(hi, i128_ty),
      ctx.getConstInt128(64L),
    )
    let combined = builder.createOr(lo128, hi128)
    let swapped = builder.createCall(bswap128, [combined])
    let half : &@IR.Value = if take_high {
      builder.createLShr(swapped, ctx.getConstInt128(64L))
    } else {
      swapped
    }
    builder.createRet(builder.createTrunc(half, i64_ty)) |> ignore
  }

  mod
}

///|
fn assert_bswap_jit_results(mod : @IR.Module) -> Unit raise {
  let jit = @JIT.LLJIT::host()
  jit.addModule(mod)
  let bswap16 : FuncRef[(UInt64) -> UInt64] = jit
    .lookup("bswap_i16")
    .unsafeToFuncRef()
  let bswap32 : FuncRef[(UInt64) -> UInt64] = jit
    .lookup("bswap_i32")
    .unsafeToFuncRef()
  let bswap64 : FuncRef[(UInt64) -> UInt64] = jit
    .lookup("bswap_i64")
    .unsafeToFuncRef()
  let bswap128_lo : FuncRef[(UInt64, UInt64) -> UInt64] = jit
    .lookup("bswap_i128_lo")
    .unsafeToFuncRef()
  let bswap128_hi : FuncRef[(UInt64, UInt64) -> UInt64] = jit
    .lookup("bswap_i128_hi")
    .unsafeToFuncRef()

  assert_eq(bswap16(0x0000UL), 0x0000UL)
  assert_eq(bswap16(0x1234UL), 0x3412UL)
  assert_eq(bswap16(0xFF01UL), 0x01FFUL)

  assert_eq(bswap32(0x00000000UL), 0x00000000UL)
  assert_eq(bswap32(0x12345678UL), 0x78563412UL)
  assert_eq(bswap32(0xAABBCCDDUL), 0xDDCCBBAAUL)

  assert_eq(bswap64(0x0000000000000000UL), 0x0000000000000000UL)
  assert_eq(bswap64(0x0123456789ABCDEFUL), 0xEFCDAB8967452301UL)

  // Byte-swapping (lo, hi) swaps bytes of hi into result lo and bytes of lo into result hi.
  let lo = 0x0123456789ABCDEFUL
  let hi = 0xFEDCBA9876543210UL
  assert_eq(bswap128_lo(lo, hi), 0x1032547698BADCFEUL)
  assert_eq(bswap128_hi(lo, hi), 0xEFCDAB8967452301UL)
  jit.close()
}

///|
test "llvm.bswap executes across i16 i32 i64 i128 unoptimized and under default<O2> with codegen" {
  let ctx = @IR.Context::new()
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())

  let unopt = build_bswap_exec_module(ctx, "bswap_exec_unopt")
  machine.configureModule(unopt)
  unopt.verify()
  machine.emitObjectToFile(unopt, "/tmp/llvm-mbt-bswap-unopt-test.o")

  let optimized = unopt.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()
  machine.emitObjectToFile(optimized, "/tmp/llvm-mbt-bswap-o2-test.o")

  assert_bswap_jit_results(unopt)
  assert_bswap_jit_results(optimized)
}

///|
test "default<O2> constant-folds llvm.bswap on i16 i32 i64" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("bswap_const_fold")
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())
  machine.configureModule(mod)
  let builder = ctx.createBuilder()

  let i16_ty = ctx.getInt16Ty()
  let i32_ty = ctx.getInt32Ty()
  let i64_ty = ctx.getInt64Ty()

  let f16 = mod.addFunction(ctx.getFunctionType(i16_ty, []), "fold16")
  builder.setInsertPoint(f16.addBasicBlock())
  builder.createRet(
    builder.createCall(mod.getIntrinsicDeclaration("llvm.bswap", [i16_ty]), [
      ctx.getConstInt16(0x0102),
    ]),
  )
  |> ignore

  let f32 = mod.addFunction(ctx.getFunctionType(i32_ty, []), "fold32")
  builder.setInsertPoint(f32.addBasicBlock())
  builder.createRet(
    builder.createCall(mod.getIntrinsicDeclaration("llvm.bswap", [i32_ty]), [
      ctx.getConstInt32(0x01020304),
    ]),
  )
  |> ignore

  let f64 = mod.addFunction(ctx.getFunctionType(i64_ty, []), "fold64")
  builder.setInsertPoint(f64.addBasicBlock())
  builder.createRet(
    builder.createCall(mod.getIntrinsicDeclaration("llvm.bswap", [i64_ty]), [
      ctx.getConstInt64(0x0102030405060708L),
    ]),
  )
  |> ignore

  mod.verify()
  let optimized = mod.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()

  guard optimized.getFunction("fold16") is Some(opt16) else {
    fail("missing fold16")
  }
  guard optimized.getFunction("fold32") is Some(opt32) else {
    fail("missing fold32")
  }
  guard optimized.getFunction("fold64") is Some(opt64) else {
    fail("missing fold64")
  }
  assert_true(opt16.to_string().contains("ret i16 513"))
  assert_true(opt32.to_string().contains("ret i32 67305985"))
  assert_true(opt64.to_string().contains("ret i64 578437695752307201"))
}
