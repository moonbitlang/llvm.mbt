///|
fn bit_count_zero_intrinsic_names() -> Array[String] {
  ["llvm.cttz", "llvm.ctlz"]
}

///|
fn bit_count_intrinsic_names() -> Array[String] {
  ["llvm.cttz", "llvm.ctlz", "llvm.ctpop"]
}

///|
test "bit-counting intrinsics verify all names scalar integer overloads signatures and reuse" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("bit_count_intrinsics")
  let i1_ty = ctx.getInt1Ty()
  for name in bit_count_zero_intrinsic_names() {
    for
      (ty, suffix) in [
        (ctx.getInt1Ty() as &@IR.Type, "i1"),
        (ctx.getInt8Ty(), "i8"),
        (ctx.getInt16Ty(), "i16"),
        (ctx.getInt32Ty(), "i32"),
        (ctx.getInt64Ty(), "i64"),
      ] {
      let intrinsic = mod.getIntrinsicDeclaration(name, [ty])
      let expected = ctx.getFunctionType(ty, [ty, i1_ty])
      assert_eq(intrinsic.getValueName(), Some(name + "." + suffix))
      assert_true(intrinsic.getType() == expected)
      guard intrinsic.getArg(0) is Some(arg) else { fail("missing argument") }
      arg.setValueName("src")
      let again = mod.getIntrinsicDeclaration(name, [ty])
      guard again.getArg(0) is Some(same_arg) else { fail("missing argument") }
      // A mutation through one wrapper must be visible through the other.
      assert_eq(same_arg.getValueName(), Some("src"))
      for (tag, zero_poison) in [("def", false), ("poison", true)] {
        let caller = mod.addFunction(
          ctx.getFunctionType(ty, [ty]),
          "call_" + name + "." + suffix + "_" + tag,
        )
        guard caller.getArg(0) is Some(val) else { fail("missing argument") }
        let builder = ctx.createBuilder()
        builder.setInsertPoint(caller.addBasicBlock())
        let flag = if zero_poison {
          ctx.getConstTrue()
        } else {
          ctx.getConstFalse()
        }
        builder.createRet(builder.createCall(intrinsic, [val, flag])) |> ignore
      }
    }
  }
  for
    (ty, suffix) in [
      (ctx.getInt1Ty() as &@IR.Type, "i1"),
      (ctx.getInt8Ty(), "i8"),
      (ctx.getInt16Ty(), "i16"),
      (ctx.getInt32Ty(), "i32"),
      (ctx.getInt64Ty(), "i64"),
    ] {
    let intrinsic = mod.getIntrinsicDeclaration("llvm.ctpop", [ty])
    let expected = ctx.getFunctionType(ty, [ty])
    assert_eq(intrinsic.getValueName(), Some("llvm.ctpop." + suffix))
    assert_true(intrinsic.getType() == expected)
    guard intrinsic.getArg(0) is Some(arg) else { fail("missing argument") }
    arg.setValueName("src")
    let again = mod.getIntrinsicDeclaration("llvm.ctpop", [ty])
    guard again.getArg(0) is Some(same_arg) else { fail("missing argument") }
    assert_eq(same_arg.getValueName(), Some("src"))
    let caller = mod.addFunction(expected, "call_llvm.ctpop." + suffix)
    guard caller.getArg(0) is Some(val) else { fail("missing argument") }
    let builder = ctx.createBuilder()
    builder.setInsertPoint(caller.addBasicBlock())
    builder.createRet(builder.createCall(intrinsic, [val])) |> ignore
  }
  // 10 cttz/ctlz declarations + 20 callers + 5 ctpop declarations + 5 callers = 40.
  inspect(mod.getFunctions().length(), content="40")
  mod.verify()
}

///|
test "bit-counting intrinsic validation rejects invalid overloads without inserting declarations" {
  let ctx = @IR.Context::new()
  let foreign = @IR.Context::new()
  let mod = ctx.addModule("invalid_bit_count_intrinsics")
  for name in bit_count_intrinsic_names() {
    for
      types in [
        [],
        [ctx.getInt32Ty() as &@IR.Type, ctx.getInt32Ty()],
        [ctx.getInt32Ty(), ctx.getInt1Ty()],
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
test "cttz and ctlz reject non-constant is_zero_poison operand during verification" {
  let ctx = @IR.Context::new()
  let i32_ty = ctx.getInt32Ty()
  let i1_ty = ctx.getInt1Ty()
  for name in bit_count_zero_intrinsic_names() {
    let mod = ctx.addModule("non_immarg_" + name)
    let intrinsic = mod.getIntrinsicDeclaration(name, [i32_ty])
    let caller = mod.addFunction(
      ctx.getFunctionType(i32_ty, [i32_ty, i1_ty]),
      "bad_caller",
    )
    guard caller.getArgs() is [val, flag] else { fail("missing arguments") }
    let builder = ctx.createBuilder()
    builder.setInsertPoint(caller.addBasicBlock())
    builder.createRet(builder.createCall(intrinsic, [val, flag])) |> ignore
    assert_builder_error(() => mod.verify(), e => e is @IR.VerificationError(_))
  }
}

///|
test "bit-counting intrinsic collisions check result parameters varargs globals and definitions" {
  let ctx = @IR.Context::new()
  let i1_ty = ctx.getInt1Ty()
  for name in bit_count_intrinsic_names() {
    let is_zero_flag = name != "llvm.ctpop"
    for
      (ty, suffix) in [
        (ctx.getInt8Ty() as &@IR.Type, "i8"),
        (ctx.getInt32Ty(), "i32"),
        (ctx.getInt64Ty(), "i64"),
      ] {
      let overload_name = name + "." + suffix
      let args : Array[&@IR.Type] = if is_zero_flag {
        [ty, i1_ty]
      } else {
        [ty]
      }
      let wrong_types : Array[@IR.FunctionType] = if is_zero_flag {
        [
          ctx.getFunctionType(ctx.getVoidTy(), args),
          ctx.getFunctionType(ty, [ty]),
          ctx.getFunctionType(ty, [ty, ty]),
          ctx.getFunctionType(ty, [ctx.getFloatTy() as &@IR.Type, i1_ty]),
          ctx.getFunctionType(ty, args, isVarArg=true),
        ]
      } else {
        [
          ctx.getFunctionType(ctx.getVoidTy(), args),
          ctx.getFunctionType(ty, [ty, i1_ty]),
          ctx.getFunctionType(ty, [ctx.getFloatTy() as &@IR.Type]),
          ctx.getFunctionType(ty, args, isVarArg=true),
        ]
      }
      for wrong_type in wrong_types {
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
      let caller = compatible.addFunction(
        ctx.getFunctionType(ty, [ty]),
        "use_" + overload_name,
      )
      guard caller.getArg(0) is Some(val) else { fail("missing argument") }
      let builder = ctx.createBuilder()
      builder.setInsertPoint(caller.addBasicBlock())
      let call_args : Array[&@IR.Value] = if is_zero_flag {
        [val, ctx.getConstFalse()]
      } else {
        [val]
      }
      builder.createRet(builder.createCall(intrinsic, call_args)) |> ignore
      compatible.verify()
    }
  }
}

///|
test "bit-counting intrinsic declarations emit canonical LLVM IR signatures" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("bit_count_ir_signatures")
  let cttz32 = mod.getIntrinsicDeclaration("llvm.cttz", [ctx.getInt32Ty()])
  let ctlz64 = mod.getIntrinsicDeclaration("llvm.ctlz", [ctx.getInt64Ty()])
  let ctpop16 = mod.getIntrinsicDeclaration("llvm.ctpop", [ctx.getInt16Ty()])
  mod.verify()
  inspect(
    cttz32,
    content=(
      #|; Function Attrs: nocallback nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i32 @llvm.cttz.i32(i32, i1 immarg) #0
      #|
    ),
  )
  inspect(
    ctlz64,
    content=(
      #|; Function Attrs: nocallback nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i64 @llvm.ctlz.i64(i64, i1 immarg) #0
      #|
    ),
  )
  inspect(
    ctpop16,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i16 @llvm.ctpop.i16(i16) #1
      #|
    ),
  )
}

///|
fn build_bit_count_exec_module(
  ctx : @IR.Context,
  mod_name : String,
) -> @IR.Module raise {
  let mod = ctx.addModule(mod_name)
  let i64_ty = ctx.getInt64Ty()
  let widths : Array[(&@IR.IntegerType, String)] = [
    (ctx.getInt1Ty(), "i1"),
    (ctx.getInt8Ty(), "i8"),
    (ctx.getInt16Ty(), "i16"),
    (ctx.getInt32Ty(), "i32"),
    (i64_ty, "i64"),
  ]
  for (ty, suffix) in widths {
    let cttz = mod.getIntrinsicDeclaration("llvm.cttz", [ty])
    let ctlz = mod.getIntrinsicDeclaration("llvm.ctlz", [ty])
    let ctpop = mod.getIntrinsicDeclaration("llvm.ctpop", [ty])

    let cases : Array[(String, @IR.Function, @IR.ConstantInt?)] = [
      ("cttz_def_" + suffix, cttz, Some(ctx.getConstFalse())),
      ("cttz_poison_" + suffix, cttz, Some(ctx.getConstTrue())),
      ("ctlz_def_" + suffix, ctlz, Some(ctx.getConstFalse())),
      ("ctlz_poison_" + suffix, ctlz, Some(ctx.getConstTrue())),
      ("ctpop_" + suffix, ctpop, None),
    ]
    for (fn_name, intrinsic, flag) in cases {
      // Keep host ABI at i64; narrow input and zero-extend result in IR.
      let function = mod.addFunction(
        ctx.getFunctionType(i64_ty, [i64_ty]),
        fn_name,
      )
      guard function.getArg(0) is Some(input) else { fail("missing argument") }
      let builder = ctx.createBuilder()
      builder.setInsertPoint(function.addBasicBlock(name="entry"))
      let narrowed : &@IR.Value = if ty.getBitWidth() < 64 {
        builder.createTrunc(input, ty)
      } else {
        input
      }
      let call_args : Array[&@IR.Value] = match flag {
        Some(f) => [narrowed, f]
        None => [narrowed]
      }
      let raw_result = builder.createCall(intrinsic, call_args)
      let widened : &@IR.Value = if ty.getBitWidth() < 64 {
        builder.createZExt(raw_result, i64_ty)
      } else {
        raw_result
      }
      builder.createRet(widened) |> ignore
    }
  }
  mod
}

///|
fn assert_bit_count_jit_results(mod : @IR.Module) -> Unit raise {
  let jit = @JIT.LLJIT::host()
  jit.addModule(mod)
  // (suffix, value, expected_cttz, expected_ctlz, expected_ctpop)
  let cases : Array[(String, UInt64, UInt64, UInt64, UInt64)] = [
    // i1
    ("i1", 0UL, 1UL, 1UL, 0UL),
    ("i1", 1UL, 0UL, 0UL, 1UL),
    // i8
    ("i8", 0UL, 8UL, 8UL, 0UL),
    ("i8", 1UL, 0UL, 7UL, 1UL),
    ("i8", 0x80UL, 7UL, 0UL, 1UL),
    ("i8", 0xFFUL, 0UL, 0UL, 8UL),
    ("i8", 0x38UL, 3UL, 2UL, 3UL),
    // i16
    ("i16", 0UL, 16UL, 16UL, 0UL),
    ("i16", 1UL, 0UL, 15UL, 1UL),
    ("i16", 0x8000UL, 15UL, 0UL, 1UL),
    ("i16", 0xFFFFUL, 0UL, 0UL, 16UL),
    ("i16", 0x0520UL, 5UL, 5UL, 3UL),
    // i32
    ("i32", 0UL, 32UL, 32UL, 0UL),
    ("i32", 1UL, 0UL, 31UL, 1UL),
    ("i32", 0x80000000UL, 31UL, 0UL, 1UL),
    ("i32", 0xFFFFFFFFUL, 0UL, 0UL, 32UL),
    ("i32", 0x00F01200UL, 9UL, 8UL, 6UL),
    // i64
    ("i64", 0UL, 64UL, 64UL, 0UL),
    ("i64", 1UL, 0UL, 63UL, 1UL),
    ("i64", 0x8000000000000000UL, 63UL, 0UL, 1UL),
    ("i64", 0xFFFFFFFFFFFFFFFFUL, 0UL, 0UL, 64UL),
    ("i64", 0x0001000080004000UL, 14UL, 15UL, 3UL),
  ]
  for (suffix, input, expected_cttz, expected_ctlz, expected_ctpop) in cases {
    let cttz_def : FuncRef[(UInt64) -> UInt64] = jit
      .lookup("cttz_def_" + suffix)
      .unsafeToFuncRef()
    let ctlz_def : FuncRef[(UInt64) -> UInt64] = jit
      .lookup("ctlz_def_" + suffix)
      .unsafeToFuncRef()
    let ctpop_fn : FuncRef[(UInt64) -> UInt64] = jit
      .lookup("ctpop_" + suffix)
      .unsafeToFuncRef()
    assert_eq(cttz_def(input), expected_cttz)
    assert_eq(ctlz_def(input), expected_ctlz)
    assert_eq(ctpop_fn(input), expected_ctpop)
    if input != 0UL {
      let cttz_poison : FuncRef[(UInt64) -> UInt64] = jit
        .lookup("cttz_poison_" + suffix)
        .unsafeToFuncRef()
      let ctlz_poison : FuncRef[(UInt64) -> UInt64] = jit
        .lookup("ctlz_poison_" + suffix)
        .unsafeToFuncRef()
      assert_eq(cttz_poison(input), expected_cttz)
      assert_eq(ctlz_poison(input), expected_ctlz)
    }
  }
  jit.close()
}

///|
test "bit-counting intrinsics execute across i1 i8 i16 i32 i64 unoptimized and under default<O2> with codegen" {
  let ctx = @IR.Context::new()
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())

  // Unoptimized IR verify + object emission + JIT execution.
  let unopt = build_bit_count_exec_module(ctx, "bit_count_exec_unopt")
  machine.configureModule(unopt)
  unopt.verify()
  machine.emitObjectToFile(unopt, "/tmp/llvm-mbt-bit-count-unopt-test.o")

  // default<O2> pass pipeline + verify + object emission + JIT execution.
  let optimized = unopt.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()
  machine.emitObjectToFile(optimized, "/tmp/llvm-mbt-bit-count-o2-test.o")

  assert_bit_count_jit_results(unopt)
  assert_bit_count_jit_results(optimized)
}

///|
test "default<O2> constant-folds bit-counting intrinsics on i8 i16 i32 i64" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("bit_count_const_fold")
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())
  machine.configureModule(mod)

  let i8_ty = ctx.getInt8Ty()
  let i16_ty = ctx.getInt16Ty()
  let i32_ty = ctx.getInt32Ty()
  let i64_ty = ctx.getInt64Ty()

  let cttz8 = mod.getIntrinsicDeclaration("llvm.cttz", [i8_ty])
  let ctlz16 = mod.getIntrinsicDeclaration("llvm.ctlz", [i16_ty])
  let ctpop32 = mod.getIntrinsicDeclaration("llvm.ctpop", [i32_ty])
  let cttz64 = mod.getIntrinsicDeclaration("llvm.cttz", [i64_ty])

  let builder = ctx.createBuilder()

  let f8 = mod.addFunction(ctx.getFunctionType(i8_ty, []), "fold_cttz8")
  builder.setInsertPoint(f8.addBasicBlock())
  builder.createRet(
    builder.createCall(cttz8, [ctx.getConstInt8(0x18), ctx.getConstFalse()]),
  )
  |> ignore

  let f16 = mod.addFunction(ctx.getFunctionType(i16_ty, []), "fold_ctlz16")
  builder.setInsertPoint(f16.addBasicBlock())
  builder.createRet(
    builder.createCall(ctlz16, [ctx.getConstInt16(0x0080), ctx.getConstFalse()]),
  )
  |> ignore

  let f32 = mod.addFunction(ctx.getFunctionType(i32_ty, []), "fold_ctpop32")
  builder.setInsertPoint(f32.addBasicBlock())
  builder.createRet(
    builder.createCall(ctpop32, [ctx.getConstInt32(0x00F01200)]),
  )
  |> ignore

  let f64 = mod.addFunction(ctx.getFunctionType(i64_ty, []), "fold_cttz64_zero")
  builder.setInsertPoint(f64.addBasicBlock())
  builder.createRet(
    builder.createCall(cttz64, [ctx.getConstInt64(0), ctx.getConstFalse()]),
  )
  |> ignore

  mod.verify()
  let optimized = mod.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()

  guard optimized.getFunction("fold_cttz8") is Some(opt8) else {
    fail("missing fold_cttz8")
  }
  guard optimized.getFunction("fold_ctlz16") is Some(opt16) else {
    fail("missing fold_ctlz16")
  }
  guard optimized.getFunction("fold_ctpop32") is Some(opt32) else {
    fail("missing fold_ctpop32")
  }
  guard optimized.getFunction("fold_cttz64_zero") is Some(opt64) else {
    fail("missing fold_cttz64_zero")
  }
  assert_true(opt8.to_string().contains("ret i8 3"))
  assert_true(opt16.to_string().contains("ret i16 8"))
  assert_true(opt32.to_string().contains("ret i32 6"))
  assert_true(opt64.to_string().contains("ret i64 64"))
}
