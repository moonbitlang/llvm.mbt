///|
fn funnel_shift_intrinsic_names() -> Array[String] {
  ["llvm.fshl", "llvm.fshr"]
}

///|
test "funnel shift intrinsics verify all names scalar integer overloads signatures and reuse" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("funnel_shift_intrinsics")
  for name in funnel_shift_intrinsic_names() {
    for
      (ty, suffix) in [
        (ctx.getInt1Ty() as &@IR.Type, "i1"),
        (ctx.getInt8Ty(), "i8"),
        (ctx.getInt16Ty(), "i16"),
        (ctx.getInt32Ty(), "i32"),
        (ctx.getInt64Ty(), "i64"),
      ] {
      let intrinsic = mod.getIntrinsicDeclaration(name, [ty])
      let expected = ctx.getFunctionType(ty, [ty, ty, ty])
      assert_eq(intrinsic.getValueName(), Some(name + "." + suffix))
      assert_true(intrinsic.getType() == expected)
      guard intrinsic.getArg(0) is Some(arg) else { fail("missing argument") }
      arg.setValueName("lhs")
      let again = mod.getIntrinsicDeclaration(name, [ty])
      guard again.getArg(0) is Some(same_arg) else { fail("missing argument") }
      // A mutation through one wrapper must be visible through the other.
      assert_eq(same_arg.getValueName(), Some("lhs"))
      let caller = mod.addFunction(expected, "call_" + name + "." + suffix)
      let builder = ctx.createBuilder()
      builder.setInsertPoint(caller.addBasicBlock())
      let args : Array[&@IR.Value] = caller.getArgs().map(arg => arg)
      builder.createRet(builder.createCall(intrinsic, args)) |> ignore
    }
  }
  inspect(mod.getFunctions().length(), content="20")
  mod.verify()
}

///|
test "funnel shift intrinsic validation rejects invalid overloads without inserting declarations" {
  let ctx = @IR.Context::new()
  let foreign = @IR.Context::new()
  let mod = ctx.addModule("invalid_funnel_shift_intrinsics")
  for name in funnel_shift_intrinsic_names() {
    for
      types in [
        [],
        [ctx.getInt32Ty() as &@IR.Type, ctx.getInt32Ty()],
        [ctx.getFloatTy()],
        [ctx.getDoubleTy()],
        [ctx.getVoidTy()],
        [ctx.getPtrTy()],
        [foreign.getInt32Ty()],
        [foreign.getInt64Ty()],
        [ctx.getFixedVectorType(ctx.getInt32Ty(), 4)],
        [ctx.getScalableVectorType(ctx.getInt64Ty(), 2)],
      ] {
      assert_builder_error(() => mod.getIntrinsicDeclaration(name, types), e => {
        e is @IR.InValidTypeError(_)
      })
    }
  }
  inspect(mod.getFunctions().length(), content="0")
  mod.verify()
}

///|
test "funnel shift intrinsic collisions check result parameters varargs globals and definitions" {
  let ctx = @IR.Context::new()
  for name in funnel_shift_intrinsic_names() {
    for
      (ty, suffix) in [
        (ctx.getInt8Ty() as &@IR.Type, "i8"),
        (ctx.getInt32Ty(), "i32"),
        (ctx.getInt64Ty(), "i64"),
      ] {
      let overload_name = name + "." + suffix
      let args : Array[&@IR.Type] = [ty, ty, ty]
      for
        wrong_type in [
          ctx.getFunctionType(ctx.getVoidTy(), args),
          ctx.getFunctionType(ty, [ty, ty]),
          ctx.getFunctionType(ty, [
            ctx.getFloatTy() as &@IR.Type,
            ctx.getFloatTy(),
            ctx.getFloatTy(),
          ]),
          ctx.getFunctionType(ty, args, isVarArg=true),
        ] {
        let mod = ctx.addModule("conflicting_function")
        mod.addFunction(wrong_type, overload_name) |> ignore
        let before = mod.to_string()
        assert_builder_error(() => mod.getIntrinsicDeclaration(name, [ty]), e => {
          e is @IR.IntrinsicError::ConflictingDeclaration(n) &&
          n == overload_name
        })
        assert_eq(mod.to_string(), before)
      }
      let globals = ctx.addModule("conflicting_global")
      globals.addGlobalVariable(ty, overload_name) |> ignore
      assert_builder_error(() => globals.getIntrinsicDeclaration(name, [ty]), e => {
        e is @IR.IntrinsicError::ConflictingDeclaration(n) && n == overload_name
      })
      let definitions = ctx.addModule("conflicting_definition")
      let definition = definitions.addFunction(
        ctx.getFunctionType(ty, args),
        overload_name,
      )
      definition.addBasicBlock() |> ignore
      assert_builder_error(
        () => definitions.getIntrinsicDeclaration(name, [ty]),
        e => {
          e is @IR.IntrinsicError::ConflictingDeclaration(n) &&
          n == overload_name
        },
      )
      let compatible = ctx.addModule("compatible_declaration")
      let declaration = compatible.addFunction(
        ctx.getFunctionType(ty, args),
        overload_name,
      )
      guard declaration.getArg(0) is Some(arg) else { fail("missing argument") }
      arg.setValueName("existing")
      let intrinsic = compatible.getIntrinsicDeclaration(name, [ty])
      guard intrinsic.getArg(0) is Some(same_arg) else {
        fail("missing argument")
      }
      assert_eq(same_arg.getValueName(), Some("existing"))
      assert_eq(compatible.getFunctions().length(), 1)
      compatible.verify()
    }
  }
}

///|
test "funnel shift fshl and fshr execute rotations and shifts with i32 and i64" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("execute_funnel_shift_intrinsics")
  let i32_ty = ctx.getInt32Ty()
  let i64_ty = ctx.getInt64Ty()

  let fshl32 = mod.getIntrinsicDeclaration("llvm.fshl", [i32_ty])
  let fshr32 = mod.getIntrinsicDeclaration("llvm.fshr", [i32_ty])
  let fshl64 = mod.getIntrinsicDeclaration("llvm.fshl", [i64_ty])
  let fshr64 = mod.getIntrinsicDeclaration("llvm.fshr", [i64_ty])

  let rotl32_fn = mod.addFunction(
    ctx.getFunctionType(i32_ty, [i32_ty, i32_ty]),
    "rotl_i32",
  )
  let rotr32_fn = mod.addFunction(
    ctx.getFunctionType(i32_ty, [i32_ty, i32_ty]),
    "rotr_i32",
  )
  let fshl32_fn = mod.addFunction(
    ctx.getFunctionType(i32_ty, [i32_ty, i32_ty, i32_ty]),
    "fshl_i32",
  )
  let rotl64_fn = mod.addFunction(
    ctx.getFunctionType(i64_ty, [i64_ty, i64_ty]),
    "rotl_i64",
  )
  let rotr64_fn = mod.addFunction(
    ctx.getFunctionType(i64_ty, [i64_ty, i64_ty]),
    "rotr_i64",
  )

  let builder = ctx.createBuilder()

  guard rotl32_fn.getArg(0) is Some(a0) && rotl32_fn.getArg(1) is Some(a1) else {
    fail("missing args")
  }
  builder.setInsertPoint(rotl32_fn.addBasicBlock())
  builder.createRet(builder.createCall(fshl32, [a0, a0, a1])) |> ignore

  guard rotr32_fn.getArg(0) is Some(b0) && rotr32_fn.getArg(1) is Some(b1) else {
    fail("missing args")
  }
  builder.setInsertPoint(rotr32_fn.addBasicBlock())
  builder.createRet(builder.createCall(fshr32, [b0, b0, b1])) |> ignore

  guard fshl32_fn.getArg(0) is Some(c0) &&
    fshl32_fn.getArg(1) is Some(c1) &&
    fshl32_fn.getArg(2) is Some(c2) else {
    fail("missing args")
  }
  builder.setInsertPoint(fshl32_fn.addBasicBlock())
  builder.createRet(builder.createCall(fshl32, [c0, c1, c2])) |> ignore

  guard rotl64_fn.getArg(0) is Some(d0) && rotl64_fn.getArg(1) is Some(d1) else {
    fail("missing args")
  }
  builder.setInsertPoint(rotl64_fn.addBasicBlock())
  builder.createRet(builder.createCall(fshl64, [d0, d0, d1])) |> ignore

  guard rotr64_fn.getArg(0) is Some(e0) && rotr64_fn.getArg(1) is Some(e1) else {
    fail("missing args")
  }
  builder.setInsertPoint(rotr64_fn.addBasicBlock())
  builder.createRet(builder.createCall(fshr64, [e0, e0, e1])) |> ignore

  mod.verify()
  let jit = @JIT.LLJIT::host()
  jit.addModule(mod)
  let rotl32 : FuncRef[(UInt32, UInt32) -> UInt32] = jit
    .lookup("rotl_i32")
    .unsafeToFuncRef()
  let rotr32 : FuncRef[(UInt32, UInt32) -> UInt32] = jit
    .lookup("rotr_i32")
    .unsafeToFuncRef()
  let fshl32_exec : FuncRef[(UInt32, UInt32, UInt32) -> UInt32] = jit
    .lookup("fshl_i32")
    .unsafeToFuncRef()
  let rotl64 : FuncRef[(UInt64, UInt64) -> UInt64] = jit
    .lookup("rotl_i64")
    .unsafeToFuncRef()
  let rotr64 : FuncRef[(UInt64, UInt64) -> UInt64] = jit
    .lookup("rotr_i64")
    .unsafeToFuncRef()

  assert_eq(rotl32(0x12345678U, 4U), 0x23456781U)
  assert_eq(rotl32(0x12345678U, 36U), 0x23456781U)
  assert_eq(rotr32(0x12345678U, 4U), 0x81234567U)
  assert_eq(fshl32_exec(0x12345678U, 0x9ABCDEF0U, 8U), 0x3456789AU)
  assert_eq(rotl64(0x0123456789ABCDEFUL, 8UL), 0x23456789ABCDEF01UL)
  assert_eq(rotr64(0x0123456789ABCDEFUL, 8UL), 0xEF0123456789ABCDUL)
  jit.close()
}
