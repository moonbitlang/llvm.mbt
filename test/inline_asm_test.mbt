///|
test "InlineAsm::get uniques per context and exposes metadata and Value properties" {
  let ctx = @IR.Context::new()
  let i64_ty = ctx.getInt64Ty()
  let ptr_ty = ctx.getPtrTy()
  let scalar_ty = ctx.getFunctionType(i64_ty, [i64_ty])
  let barrier_ty = ctx.getFunctionType(ctx.getVoidTy(), [ptr_ty])

  let asm1 = @IR.InlineAsm::get(scalar_ty, "", "=r,0", true)
  let asm2 = @IR.InlineAsm::get(scalar_ty, "", "=r,0", true)
  let asm_no_side = @IR.InlineAsm::get(scalar_ty, "", "=r,0", false)
  let asm_intel = @IR.InlineAsm::get(
    barrier_ty,
    "nop",
    "r,~{memory}",
    true,
    isAlignStack=true,
    dialect=Intel,
    canThrow=true,
  )

  assert_true(asm1 == asm2)
  assert_true(asm1 != asm_no_side)
  assert_true(asm1.getContext() == ctx)
  assert_true(asm1.getFunctionType() == scalar_ty)
  assert_eq(asm1.getAsmString(), "")
  assert_eq(asm1.getConstraintString(), "=r,0")
  assert_true(asm1.hasSideEffects())
  assert_false(asm1.isAlignStack())
  assert_eq(asm1.getDialect(), @IR.InlineAsmDialect::ATT)
  assert_false(asm1.canThrow())

  assert_false(asm_no_side.hasSideEffects())

  assert_true(asm_intel.getFunctionType() == barrier_ty)
  assert_eq(asm_intel.getAsmString(), "nop")
  assert_eq(asm_intel.getConstraintString(), "r,~{memory}")
  assert_true(asm_intel.hasSideEffects())
  assert_true(asm_intel.isAlignStack())
  assert_eq(asm_intel.getDialect(), @IR.InlineAsmDialect::Intel)
  assert_true(asm_intel.canThrow())

  // Value classification: InlineAsm is a ptr-typed Value, not a Constant.
  assert_true(asm1.asValueEnum() is InlineAsm(_))
  assert_true(asm1.getType().asTypeEnum() is PointerType(_))
  assert_true(asm1.tryAsConstant() is None)
  assert_true(asm1.tryAsConstantEnum() is None)
}

///|
test "InlineAsm emits canonical black_box scalar and memory-barrier IR and reuses across modules" {
  let ctx = @IR.Context::new()
  let i32_ty = ctx.getInt32Ty()
  let i64_ty = ctx.getInt64Ty()
  let ptr_ty = ctx.getPtrTy()
  let void_ty = ctx.getVoidTy()

  let scalar_i64_ty = ctx.getFunctionType(i64_ty, [i64_ty])
  let scalar_i32_ty = ctx.getFunctionType(i32_ty, [i32_ty])
  let barrier_ty = ctx.getFunctionType(void_ty, [ptr_ty])

  let bb_i64 = @IR.InlineAsm::get(scalar_i64_ty, "", "=r,0", true)
  let bb_i32 = @IR.InlineAsm::get(scalar_i32_ty, "", "=r,0", true)
  let bb_mem = @IR.InlineAsm::get(barrier_ty, "", "r,~{memory}", true)

  let mod1 = ctx.addModule("black_box_ir_1")
  let builder = ctx.createBuilder()

  let f64 = mod1.addFunction(scalar_i64_ty, "black_box_i64")
  guard f64.getArg(0) is Some(x64) else { fail("missing arg") }
  builder.setInsertPoint(f64.addBasicBlock(name="entry"))
  let call64 = builder.createInlineAsmCall(bb_i64, [x64], name="opaque")
  builder.createRet(call64) |> ignore
  inspect(
    call64,
    content="  %opaque = call i64 asm sideeffect \"\", \"=r,0\"(i64 %0)",
  )

  let f32 = mod1.addFunction(scalar_i32_ty, "black_box_i32_via_callptr")
  guard f32.getArg(0) is Some(x32) else { fail("missing arg") }
  builder.setInsertPoint(f32.addBasicBlock(name="entry"))
  let call32 = builder.createCallPtr(bb_i32, scalar_i32_ty, [x32], name="v")
  builder.createRet(call32) |> ignore
  inspect(
    call32,
    content="  %v = call i32 asm sideeffect \"\", \"=r,0\"(i32 %0)",
  )

  let fmem = mod1.addFunction(barrier_ty, "black_box_mem")
  guard fmem.getArg(0) is Some(slot) else { fail("missing arg") }
  builder.setInsertPoint(fmem.addBasicBlock(name="entry"))
  let call_mem = builder.createInlineAsmCall(bb_mem, [slot])
  builder.createRetVoid() |> ignore
  inspect(
    call_mem,
    content="  call void asm sideeffect \"\", \"r,~{memory}\"(ptr %0)",
  )
  mod1.verify()

  // Same context-owned InlineAsm can be called from a second module.
  let mod2 = ctx.addModule("black_box_ir_2")
  let f2 = mod2.addFunction(scalar_i64_ty, "reuse_black_box")
  guard f2.getArg(0) is Some(y64) else { fail("missing arg") }
  builder.setInsertPoint(f2.addBasicBlock(name="entry"))
  builder.createRet(builder.createInlineAsmCall(bb_i64, [y64])) |> ignore
  mod2.verify()
}

///|
test "createInlineAsmCall validates position ownership argument types NUL names and verifier rejects bad constraints" {
  let ctx = @IR.Context::new()
  let foreign_ctx = @IR.Context::new()
  let mod = ctx.addModule("inline_asm_errors")
  let other_mod = ctx.addModule("inline_asm_other")
  let i32_ty = ctx.getInt32Ty()
  let i64_ty = ctx.getInt64Ty()
  let asm_ty = ctx.getFunctionType(i64_ty, [i64_ty])
  let asm_val = @IR.InlineAsm::get(asm_ty, "", "=r,0", true)
  let foreign_asm = @IR.InlineAsm::get(
    foreign_ctx.getFunctionType(foreign_ctx.getInt64Ty(), [
      foreign_ctx.getInt64Ty(),
    ]),
    "",
    "=r,0",
    true,
  )

  let builder = ctx.createBuilder()
  // Unset position.
  assert_builder_error(
    () => builder.createInlineAsmCall(asm_val, [ctx.getConstInt64(1L)]),
    e => e is @IR.BuilderError::UnsetPosition,
  )

  let f = mod.addFunction(ctx.getFunctionType(i64_ty, [i64_ty]), "caller")
  guard f.getArg(0) is Some(arg) else { fail("missing arg") }
  let other_f = other_mod.addFunction(
    ctx.getFunctionType(i64_ty, [i64_ty]),
    "other",
  )
  guard other_f.getArg(0) is Some(other_arg) else { fail("missing arg") }
  builder.setInsertPoint(f.addBasicBlock(name="entry"))

  // Foreign InlineAsm context.
  assert_builder_error(() => builder.createInlineAsmCall(foreign_asm, [arg]), e => {
    e is @IR.ValueOwnerError::ContextMismatch
  })
  // Foreign argument context.
  assert_builder_error(
    () => builder.createInlineAsmCall(asm_val, [foreign_ctx.getConstInt64(1L)]),
    e => e is @IR.ValueOwnerError::ContextMismatch,
  )
  // Foreign argument module.
  assert_builder_error(
    () => builder.createInlineAsmCall(asm_val, [other_arg]),
    e => e is @IR.ValueOwnerError::ModuleMismatch,
  )
  // Argument count mismatch.
  assert_builder_error(() => builder.createInlineAsmCall(asm_val, []), e => {
    e is @IR.BuilderError::InValidArgument(_)
  })
  // Argument type mismatch.
  assert_builder_error(
    () => builder.createInlineAsmCall(asm_val, [ctx.getConstInt32(1)]),
    e => e is @IR.BuilderError::InValidArgument(_),
  )
  // Vararg inline asm: too few arguments or mismatched fixed prefix.
  let vararg_asm = @IR.InlineAsm::get(
    ctx.getFunctionType(i32_ty, [i32_ty], isVarArg=true),
    "",
    "=r,0",
    true,
  )
  assert_builder_error(() => builder.createInlineAsmCall(vararg_asm, []), e => {
    e is @IR.BuilderError::InValidArgument(_)
  })
  assert_builder_error(() => builder.createInlineAsmCall(vararg_asm, [arg]), e => {
    e is @IR.BuilderError::InValidArgument(_)
  })
  // Embedded NUL in result name.
  assert_builder_error(
    () => builder.createInlineAsmCall(asm_val, [arg], name="bad\u0000name"),
    e => e is @IR.StringError::ContainsNul,
  )
  builder.createRet(arg) |> ignore
  mod.verify()
}

///|
test "LLVM verifier rejects musttail inline-asm calls and taking the address of InlineAsm" {
  let ctx = @IR.Context::new()
  let i64_ty = ctx.getInt64Ty()
  let ptr_ty = ctx.getPtrTy()
  let asm_ty = ctx.getFunctionType(i64_ty, [i64_ty])
  let asm_val = @IR.InlineAsm::get(asm_ty, "", "=r,0", true)
  let builder = ctx.createBuilder()

  // musttail is illegal on inline-assembly calls.
  let mod_musttail = ctx.addModule("inline_asm_musttail")
  let f_mt = mod_musttail.addFunction(asm_ty, "bad_musttail")
  guard f_mt.getArg(0) is Some(arg) else { fail("missing arg") }
  builder.setInsertPoint(f_mt.addBasicBlock())
  let call = builder.createInlineAsmCall(asm_val, [arg])
  call.setTailCallKind(MustTail)
  builder.createRet(call) |> ignore
  assert_builder_error(() => mod_musttail.verify(), e => {
    e is @IR.VerificationError(msg) &&
    msg.contains("cannot use musttail call with inline asm")
  })

  // InlineAsm may only be used as a call callee, not as a regular pointer value.
  let mod_addr = ctx.addModule("inline_asm_addr")
  let f_addr = mod_addr.addFunction(ctx.getFunctionType(ptr_ty, []), "bad_addr")
  builder.setInsertPoint(f_addr.addBasicBlock())
  builder.createRet(asm_val) |> ignore
  assert_builder_error(() => mod_addr.verify(), e => {
    e is @IR.VerificationError(msg) &&
    msg.contains("Cannot take the address of an inline asm")
  })
}

///|
fn build_black_box_exec_module(
  ctx : @IR.Context,
  mod_name : String,
) -> @IR.Module raise {
  let mod = ctx.addModule(mod_name)
  let i64_ty = ctx.getInt64Ty()
  let ptr_ty = ctx.getPtrTy()
  let void_ty = ctx.getVoidTy()
  let pair_ty = ctx.getStructType([i64_ty, i64_ty])

  let scalar_ty = ctx.getFunctionType(i64_ty, [i64_ty])
  let barrier_ty = ctx.getFunctionType(void_ty, [ptr_ty])
  let bb_scalar = @IR.InlineAsm::get(scalar_ty, "", "=r,0", true)
  let bb_mem = @IR.InlineAsm::get(barrier_ty, "", "r,~{memory}", true)
  let builder = ctx.createBuilder()

  // Scalar black_box on a constant: must survive O2 without folding away the asm.
  let f_const = mod.addFunction(
    ctx.getFunctionType(i64_ty, []),
    "black_box_const_plus_one",
  )
  builder.setInsertPoint(f_const.addBasicBlock(name="entry"))
  let opaque_val = builder.createInlineAsmCall(
    bb_scalar,
    [ctx.getConstInt64(41L)],
    name="opaque",
  )
  builder.createRet(builder.createAdd(opaque_val, ctx.getConstInt64(1L)))
  |> ignore

  // Scalar black_box on a runtime argument.
  let f_scalar = mod.addFunction(scalar_ty, "black_box_i64")
  guard f_scalar.getArg(0) is Some(val) else { fail("missing arg") }
  builder.setInsertPoint(f_scalar.addBasicBlock(name="entry"))
  builder.createRet(builder.createInlineAsmCall(bb_scalar, [val])) |> ignore

  // Aggregate/memory-barrier black_box via stack alloca + ptr barrier + reload.
  let f_agg = mod.addFunction(
    ctx.getFunctionType(i64_ty, [i64_ty, i64_ty]),
    "black_box_pair_sum",
  )
  guard f_agg.getArgs() is [a, b] else { fail("missing args") }
  builder.setInsertPoint(f_agg.addBasicBlock(name="entry"))
  let slot = builder.createAlloca(pair_ty, name="slot")
  let p0 = builder.createGEP(
    slot,
    pair_ty,
    [ctx.getConstInt32(0), ctx.getConstInt32(0)],
    name="p0",
  )
  let p1 = builder.createGEP(
    slot,
    pair_ty,
    [ctx.getConstInt32(0), ctx.getConstInt32(1)],
    name="p1",
  )
  builder.createStore(a, p0) |> ignore
  builder.createStore(b, p1) |> ignore
  builder.createInlineAsmCall(bb_mem, [slot]) |> ignore
  let r0 = builder.createLoad(i64_ty, p0, name="r0")
  let r1 = builder.createLoad(i64_ty, p1, name="r1")
  builder.createRet(builder.createAdd(r0, r1)) |> ignore

  mod
}

///|
fn assert_black_box_jit_results(mod : @IR.Module) -> Unit raise {
  let jit = @JIT.LLJIT::host()
  jit.addModule(mod)
  let const_fn : FuncRef[() -> Int64] = jit
    .lookup("black_box_const_plus_one")
    .unsafeToFuncRef()
  let scalar_fn : FuncRef[(Int64) -> Int64] = jit
    .lookup("black_box_i64")
    .unsafeToFuncRef()
  let pair_fn : FuncRef[(Int64, Int64) -> Int64] = jit
    .lookup("black_box_pair_sum")
    .unsafeToFuncRef()
  assert_eq(const_fn(), 42L)
  assert_eq(scalar_fn(0L), 0L)
  assert_eq(scalar_fn(-123456789L), -123456789L)
  assert_eq(scalar_fn(9223372036854775807L), 9223372036854775807L)
  assert_eq(pair_fn(17L, 25L), 42L)
  assert_eq(pair_fn(-100L, 40L), -60L)
  jit.close()
}

///|
test "InlineAsm black_box survives default<O2>, emits native object, and executes in LLJIT" {
  let ctx = @IR.Context::new()
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())

  let unopt = build_black_box_exec_module(ctx, "black_box_unopt")
  machine.configureModule(unopt)
  unopt.verify()
  machine.emitObjectToFile(unopt, "/tmp/llvm-mbt-inline-asm-unopt-test.o")

  let optimized = unopt.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()
  machine.emitObjectToFile(optimized, "/tmp/llvm-mbt-inline-asm-o2-test.o")

  // Side-effecting black_box must prevent constant folding of 41 + 1 under O2.
  guard optimized.getFunction("black_box_const_plus_one") is Some(opt_const) else {
    fail("missing black_box_const_plus_one")
  }
  assert_true(opt_const.to_string().contains("asm sideeffect \"\", \"=r,0\""))
  assert_false(opt_const.to_string().contains("ret i64 42"))

  guard optimized.getFunction("black_box_pair_sum") is Some(opt_pair) else {
    fail("missing black_box_pair_sum")
  }
  assert_true(
    opt_pair.to_string().contains("asm sideeffect \"\", \"r,~{memory}\""),
  )

  assert_black_box_jit_results(unopt)
  assert_black_box_jit_results(optimized)
}
