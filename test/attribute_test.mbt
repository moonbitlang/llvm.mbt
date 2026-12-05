///|
test "Add and Remove Function Attributes" {
  let ctx = Context::new()
  let mod = ctx.addModule("demo")
  let builder = ctx.createBuilder()
  let i32_ty = ctx.getInt32Ty()
  let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
  let fval = mod.addFunction(fty, "add_demo")
  let bb = fval.addBasicBlock(name="entry")
  let arg1 = fval.getArg(0).unwrap()
  let arg2 = fval.getArg(1).unwrap()
  builder.setInsertPoint(bb)
  let add = builder.createAdd(arg1, arg2, name="sum")
  let _ = builder.createRet(add)
  fval.addFnAttr(NoInline)
  fval.addFnAttr(AlwaysInline)
  fval.addFnAttr(AllocSize(32))
  fval.addFnAttr(NoUnwind)
  fval.addFnAttr(NoAlias)
  assert_eq(fval.countFnAttrs(), 5)
  let expect =
    #|; Function Attrs: alwaysinline noalias noinline nounwind allocsize(0,32)
    #|define i32 @add_demo(i32 %0, i32 %1) #0 {
    #|entry:
    #|  %sum = add i32 %0, %1
    #|  ret i32 %sum
    #|}
    #|
  inspect(fval, content=expect)
  fval.removeFnAttr(AlwaysInline)
  let expect =
    #|; Function Attrs: noalias noinline nounwind allocsize(0,32)
    #|define i32 @add_demo(i32 %0, i32 %1) #0 {
    #|entry:
    #|  %sum = add i32 %0, %1
    #|  ret i32 %sum
    #|}
    #|
  inspect(fval, content=expect)
}

///|
test "Add and Remove Function Parameter Attributes" {
  let ctx = Context::new()
  let mod = ctx.addModule("demo")
  let builder = ctx.createBuilder()
  let i32_ty = ctx.getInt32Ty()
  let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
  let fval = mod.addFunction(fty, "add_demo")
  let bb = fval.addBasicBlock(name="entry")
  let arg1 = fval.getArg(0).unwrap()
  let arg2 = fval.getArg(1).unwrap()
  builder.setInsertPoint(bb)
  let add = builder.createAdd(arg1, arg2, name="sum")
  let _ = builder.createRet(add)
  arg1.addAttr(NonNull)
  arg1.addAttr(InReg)
  arg2.addAttr(NoAlias)
  let expect =
    #|define i32 @add_demo(i32 inreg nonnull %0, i32 noalias %1) {
    #|entry:
    #|  %sum = add i32 %0, %1
    #|  ret i32 %sum
    #|}
    #|
  inspect(fval, content=expect)
}

///|
test "Add and Remove Function Return Value Attributes" {
  let ctx = Context::new()
  let mod = ctx.addModule("demo")
  let builder = ctx.createBuilder()
  let i32_ty = ctx.getInt32Ty()
  let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
  let fval = mod.addFunction(fty, "add_demo")
  let bb = fval.addBasicBlock(name="entry")
  let arg1 = fval.getArg(0).unwrap()
  let arg2 = fval.getArg(1).unwrap()
  builder.setInsertPoint(bb)
  let add = builder.createAdd(arg1, arg2, name="sum")
  let _ = builder.createRet(add)
  fval.addRetAttr(NoAlias)
  fval.addRetAttr(NonNull)
  let expect =
    #|define noalias nonnull i32 @add_demo(i32 %0, i32 %1) {
    #|entry:
    #|  %sum = add i32 %0, %1
    #|  ret i32 %sum
    #|}
    #|
  inspect(fval, content=expect)
  fval.removeRetAttr(NoAlias)
  let expect =
    #|define nonnull i32 @add_demo(i32 %0, i32 %1) {
    #|entry:
    #|  %sum = add i32 %0, %1
    #|  ret i32 %sum
    #|}
    #|
  inspect(fval, content=expect)
}

///|
test "ParamAttr StructRet equality and add/remove on Function, Argument, and CallInst" {
  let ctx = Context::new()
  let sret_ty = ctx.getStructType([
    ctx.getInt64Ty(),
    ctx.getInt64Ty(),
    ctx.getInt64Ty(),
  ])
  let other_ty = ctx.getStructType([ctx.getInt64Ty(), ctx.getInt64Ty()])
  assert_true(
    @IR.ParamAttr::StructRet(sret_ty) == @IR.ParamAttr::StructRet(sret_ty),
  )
  assert_true(
    @IR.ParamAttr::StructRet(sret_ty) != @IR.ParamAttr::StructRet(other_ty),
  )
  assert_true(@IR.ParamAttr::StructRet(sret_ty) != @IR.ParamAttr::NoAlias)

  let mod = ctx.addModule("sret_attrs")
  let ptr_ty = ctx.getPtrTy()
  let i64_ty = ctx.getInt64Ty()
  let callee_ty = ctx.getFunctionType(ctx.getVoidTy(), [ptr_ty, i64_ty])
  let callee = mod.addFunction(callee_ty, "fill_triple")
  callee.addParamAttr(0, StructRet(sret_ty))
  callee.addParamAttr(0, NoAlias)
  inspect(
    callee,
    content=(
      #|declare void @fill_triple(ptr noalias sret({ i64, i64, i64 }), i64)
      #|
    ),
  )

  callee.removeParamAttr(0, StructRet(sret_ty))
  inspect(
    callee,
    content=(
      #|declare void @fill_triple(ptr noalias, i64)
      #|
    ),
  )

  guard callee.getArg(0) is Some(arg0) else { fail("missing arg0") }
  arg0.addAttr(StructRet(sret_ty))
  inspect(
    callee,
    content=(
      #|declare void @fill_triple(ptr noalias sret({ i64, i64, i64 }), i64)
      #|
    ),
  )
  arg0.removeAttr(StructRet(sret_ty))
  inspect(
    callee,
    content=(
      #|declare void @fill_triple(ptr noalias, i64)
      #|
    ),
  )
  callee.addParamAttr(0, StructRet(sret_ty))

  let caller = mod.addFunction(
    ctx.getFunctionType(ctx.getVoidTy(), []),
    "caller",
  )
  let builder = ctx.createBuilder()
  builder.setInsertPoint(caller.addBasicBlock(name="entry"))
  let slot = builder.createAlloca(sret_ty, name="slot")
  let call = builder.createCall(callee, [slot, ctx.getConstInt64(7)])
  call.addParamAttr(0, StructRet(sret_ty))
  call.addParamAttr(0, NoAlias)
  inspect(
    call,
    content="  call void @fill_triple(ptr noalias sret({ i64, i64, i64 }) %slot, i64 7)",
  )
  call.removeParamAttr(0, StructRet(sret_ty))
  inspect(call, content="  call void @fill_triple(ptr noalias %slot, i64 7)")
  call.addParamAttr(0, StructRet(sret_ty))
  builder.createRetVoid() |> ignore
  mod.verify()

  for bad_index in [-1, 2] {
    try callee.addParamAttr(bad_index, StructRet(sret_ty)) catch {
      @IR.IndexOutOfBounds(_) => ()
    } noraise {
      _ => fail("expected IndexOutOfBounds on Function::addParamAttr")
    }
    try callee.removeParamAttr(bad_index, StructRet(sret_ty)) catch {
      @IR.IndexOutOfBounds(_) => ()
    } noraise {
      _ => fail("expected IndexOutOfBounds on Function::removeParamAttr")
    }
    try call.addParamAttr(bad_index, StructRet(sret_ty)) catch {
      @IR.IndexOutOfBounds(_) => ()
    } noraise {
      _ => fail("expected IndexOutOfBounds on CallInst::addParamAttr")
    }
    try call.removeParamAttr(bad_index, StructRet(sret_ty)) catch {
      @IR.IndexOutOfBounds(_) => ()
    } noraise {
      _ => fail("expected IndexOutOfBounds on CallInst::removeParamAttr")
    }
  }
}

///|
test "StructRet large >16B struct passes verify, O2, TargetMachine emission, and JIT execution" {
  let ctx = Context::new()
  let mod = ctx.addModule("sret_aapcs64")
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())
  machine.configureModule(mod)

  let i64_ty = ctx.getInt64Ty()
  let ptr_ty = ctx.getPtrTy()
  // 24-byte struct (> 16 bytes, requires sret / x8 indirect result on AAPCS64).
  let large_ty = ctx.getStructType([i64_ty, i64_ty, i64_ty], name="LargeTriple")
  assert_eq(mod.getDataLayout().getTypeStoreSize(large_ty), 24)

  let callee_ty = ctx.getFunctionType(ctx.getVoidTy(), [
    ptr_ty, i64_ty, i64_ty, i64_ty,
  ])
  let callee = mod.addFunction(callee_ty, "make_triple")
  callee.addFnAttr(NoInline)
  callee.addParamAttr(0, StructRet(large_ty))
  callee.addParamAttr(0, NoAlias)
  guard callee.getArgs() is [out_ptr, a, b, c] else {
    fail("missing callee arguments")
  }
  let builder = ctx.createBuilder()
  builder.setInsertPoint(callee.addBasicBlock(name="entry"))
  let f0 = builder.createGEP(out_ptr, large_ty, [
    ctx.getConstInt32(0),
    ctx.getConstInt32(0),
  ])
  builder.createStore(a, f0) |> ignore
  let f1 = builder.createGEP(out_ptr, large_ty, [
    ctx.getConstInt32(0),
    ctx.getConstInt32(1),
  ])
  builder.createStore(b, f1) |> ignore
  let f2 = builder.createGEP(out_ptr, large_ty, [
    ctx.getConstInt32(0),
    ctx.getConstInt32(2),
  ])
  builder.createStore(c, f2) |> ignore
  builder.createRetVoid() |> ignore

  let caller_ty = ctx.getFunctionType(i64_ty, [i64_ty, i64_ty, i64_ty])
  let caller = mod.addFunction(caller_ty, "sum_triple")
  guard caller.getArgs() is [x, y, z] else { fail("missing caller arguments") }
  builder.setInsertPoint(caller.addBasicBlock(name="entry"))
  let slot = builder.createAlloca(large_ty, name="ret_slot")
  let call = builder.createCall(callee, [slot, x, y, z])
  call.addParamAttr(0, StructRet(large_ty))
  call.addParamAttr(0, NoAlias)
  let p0 = builder.createGEP(slot, large_ty, [
    ctx.getConstInt32(0),
    ctx.getConstInt32(0),
  ])
  let p1 = builder.createGEP(slot, large_ty, [
    ctx.getConstInt32(0),
    ctx.getConstInt32(1),
  ])
  let p2 = builder.createGEP(slot, large_ty, [
    ctx.getConstInt32(0),
    ctx.getConstInt32(2),
  ])
  let v0 = builder.createLoad(i64_ty, p0)
  let v1 = builder.createLoad(i64_ty, p1)
  let v2 = builder.createLoad(i64_ty, p2)
  let s01 = builder.createAdd(v0, v1)
  let sum = builder.createAdd(s01, v2)
  builder.createRet(sum) |> ignore

  mod.verify()
  assert_true(mod.to_string().contains("sret(%LargeTriple)"))

  let optimized = mod.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()
  machine.emitObjectToFile(optimized, "/tmp/llvm-mbt-sret-aapcs64-test.o")

  let jit = @JIT.LLJIT::host()
  jit.addModule(optimized)
  let fn_ref : FuncRef[(Int64, Int64, Int64) -> Int64] = jit
    .lookup("sum_triple")
    .unsafeToFuncRef()
  assert_eq(fn_ref(10L, 20L, 30L), 60L)
  jit.close()
}

///|
test "StructRet rejects invalid IR placements in Module::verify" {
  let ctx = Context::new()
  let i64_ty = ctx.getInt64Ty()
  let struct_ty = ctx.getStructType([i64_ty, i64_ty, i64_ty])

  // 1. sret on non-pointer parameter fails verification.
  let mod_non_ptr = ctx.addModule("sret_non_ptr")
  let bad_non_ptr = mod_non_ptr.addFunction(
    ctx.getFunctionType(ctx.getVoidTy(), [i64_ty]),
    "bad_non_ptr",
  )
  bad_non_ptr.addParamAttr(0, StructRet(struct_ty))
  try mod_non_ptr.verify() catch {
    @IR.VerificationError(msg) => assert_false(msg.is_empty())
  } noraise {
    _ => fail("expected VerificationError for non-pointer sret parameter")
  }

  // 2. sret on function returning non-void fails verification.
  let mod_non_void = ctx.addModule("sret_non_void")
  let bad_non_void = mod_non_void.addFunction(
    ctx.getFunctionType(i64_ty, [ctx.getPtrTy()]),
    "bad_non_void",
  )
  bad_non_void.addParamAttr(0, StructRet(struct_ty))
  try mod_non_void.verify() catch {
    @IR.VerificationError(msg) => assert_false(msg.is_empty())
  } noraise {
    _ => fail("expected VerificationError for non-void return with sret")
  }

  // 3. Multiple sret parameters on one function fails verification.
  let mod_multi = ctx.addModule("sret_multi")
  let bad_multi = mod_multi.addFunction(
    ctx.getFunctionType(ctx.getVoidTy(), [ctx.getPtrTy(), ctx.getPtrTy()]),
    "bad_multi",
  )
  bad_multi.addParamAttr(0, StructRet(struct_ty))
  bad_multi.addParamAttr(1, StructRet(struct_ty))
  try mod_multi.verify() catch {
    @IR.VerificationError(msg) => assert_false(msg.is_empty())
  } noraise {
    _ => fail("expected VerificationError for multiple sret parameters")
  }

  // 4. sret on non-pointer call-site argument fails verification.
  let mod_call_non_ptr = ctx.addModule("sret_call_non_ptr")
  let callee_i64 = mod_call_non_ptr.addFunction(
    ctx.getFunctionType(ctx.getVoidTy(), [i64_ty]),
    "callee_i64",
  )
  let caller_bad = mod_call_non_ptr.addFunction(
    ctx.getFunctionType(ctx.getVoidTy(), []),
    "caller_bad",
  )
  let builder = ctx.createBuilder()
  builder.setInsertPoint(caller_bad.addBasicBlock(name="entry"))
  let bad_call = builder.createCall(callee_i64, [ctx.getConstInt64(42)])
  bad_call.addParamAttr(0, StructRet(struct_ty))
  builder.createRetVoid() |> ignore
  try mod_call_non_ptr.verify() catch {
    @IR.VerificationError(msg) => assert_false(msg.is_empty())
  } noraise {
    _ => fail("expected VerificationError for non-pointer sret call argument")
  }
}
