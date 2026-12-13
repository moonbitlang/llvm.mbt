///|
fn sat_fp_to_int_names() -> Array[String] {
  ["llvm.fptosi.sat", "llvm.fptoui.sat"]
}

///|
test "saturating float-to-int intrinsics verify all integer and floating-point overload combinations and reuse" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("sat_fp_to_int_intrinsics")
  let int_types : Array[(&@IR.Type, String)] = [
    (ctx.getInt1Ty(), "i1"),
    (ctx.getInt8Ty(), "i8"),
    (ctx.getInt16Ty(), "i16"),
    (ctx.getInt32Ty(), "i32"),
    (ctx.getInt64Ty(), "i64"),
    (ctx.getInt128Ty(), "i128"),
  ]
  let fp_types : Array[(&@IR.Type, String)] = [
    (ctx.getHalfTy(), "f16"),
    (ctx.getBFloatTy(), "bf16"),
    (ctx.getFloatTy(), "f32"),
    (ctx.getDoubleTy(), "f64"),
    (ctx.getFP128Ty(), "f128"),
  ]
  for name in sat_fp_to_int_names() {
    for (int_ty, int_suffix) in int_types {
      for (fp_ty, fp_suffix) in fp_types {
        let overload_name = name + "." + int_suffix + "." + fp_suffix
        let intrinsic = mod.getIntrinsicDeclaration(name, [int_ty, fp_ty])
        let expected = ctx.getFunctionType(int_ty, [fp_ty])
        assert_eq(intrinsic.getValueName(), Some(overload_name))
        assert_true(intrinsic.getType() == expected)
        guard intrinsic.getArg(0) is Some(arg) else { fail("missing argument") }
        arg.setValueName("src")
        let again = mod.getIntrinsicDeclaration(name, [int_ty, fp_ty])
        guard again.getArg(0) is Some(same_arg) else {
          fail("missing argument")
        }
        assert_eq(same_arg.getValueName(), Some("src"))
        let caller = mod.addFunction(expected, "call_" + overload_name)
        guard caller.getArg(0) is Some(val) else { fail("missing argument") }
        let builder = ctx.createBuilder()
        builder.setInsertPoint(caller.addBasicBlock())
        builder.createRet(builder.createCall(intrinsic, [val])) |> ignore
      }
    }
  }
  // 2 names * 6 integer widths * 5 fp types * (1 declaration + 1 caller) = 120.
  inspect(mod.getFunctions().length(), content="120")
  mod.verify()
}

///|
test "saturating float-to-int validation rejects invalid overload counts orders kinds vectors and foreign contexts" {
  let ctx = @IR.Context::new()
  let foreign = @IR.Context::new()
  let mod = ctx.addModule("invalid_sat_fp_to_int")
  let i32_ty = ctx.getInt32Ty()
  let f64_ty = ctx.getDoubleTy()
  for name in sat_fp_to_int_names() {
    for
      types in [
        [],
        [i32_ty as &@IR.Type],
        [f64_ty],
        [i32_ty, f64_ty, i32_ty],
        [f64_ty, i32_ty],
        [i32_ty, i32_ty],
        [f64_ty, f64_ty],
        [ctx.getVoidTy(), f64_ty],
        [ctx.getPtrTy(), f64_ty],
        [i32_ty, ctx.getPtrTy()],
        [foreign.getInt32Ty(), f64_ty],
        [i32_ty, foreign.getDoubleTy()],
        [ctx.getFixedVectorType(i32_ty, 4), f64_ty],
        [i32_ty, ctx.getFixedVectorType(f64_ty, 4)],
        [ctx.getFixedVectorType(i32_ty, 4), ctx.getFixedVectorType(f64_ty, 4)],
        [
          ctx.getScalableVectorType(i32_ty, 2),
          ctx.getScalableVectorType(f64_ty, 2),
        ],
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
test "saturating float-to-int collisions check signatures varargs globals definitions and reuse" {
  let ctx = @IR.Context::new()
  let i32_ty = ctx.getInt32Ty()
  let f32_ty = ctx.getFloatTy()
  let f64_ty = ctx.getDoubleTy()
  for name in sat_fp_to_int_names() {
    let overload_name = name + ".i32.f64"
    for
      wrong_type in [
        ctx.getFunctionType(ctx.getVoidTy(), [f64_ty]),
        ctx.getFunctionType(ctx.getInt64Ty(), [f64_ty]),
        ctx.getFunctionType(i32_ty, [f32_ty]),
        ctx.getFunctionType(i32_ty, [f64_ty, f64_ty]),
        ctx.getFunctionType(i32_ty, [f64_ty], isVarArg=true),
      ] {
      let mod = ctx.addModule("sat_conflict_fn")
      mod.addFunction(wrong_type, overload_name) |> ignore
      let before = mod.to_string()
      assert_builder_error(
        () => mod.getIntrinsicDeclaration(name, [i32_ty, f64_ty]),
        e => {
          e is @IR.IntrinsicError::ConflictingDeclaration(n) &&
          n == overload_name
        },
      )
      assert_eq(mod.to_string(), before)
    }
    let globals = ctx.addModule("sat_conflict_global")
    globals.addGlobalVariable(i32_ty, overload_name) |> ignore
    assert_builder_error(
      () => globals.getIntrinsicDeclaration(name, [i32_ty, f64_ty]),
      e => {
        e is @IR.IntrinsicError::ConflictingDeclaration(n) && n == overload_name
      },
    )
    let definitions = ctx.addModule("sat_conflict_def")
    let def = definitions.addFunction(
      ctx.getFunctionType(i32_ty, [f64_ty]),
      overload_name,
    )
    def.addBasicBlock() |> ignore
    assert_builder_error(
      () => definitions.getIntrinsicDeclaration(name, [i32_ty, f64_ty]),
      e => {
        e is @IR.IntrinsicError::ConflictingDeclaration(n) && n == overload_name
      },
    )
    let compatible = ctx.addModule("sat_compatible")
    let existing = compatible.addFunction(
      ctx.getFunctionType(i32_ty, [f64_ty]),
      overload_name,
    )
    guard existing.getArg(0) is Some(arg) else { fail("missing argument") }
    arg.setValueName("existing")
    let intrinsic = compatible.getIntrinsicDeclaration(name, [i32_ty, f64_ty])
    guard intrinsic.getArg(0) is Some(same_arg) else {
      fail("missing argument")
    }
    assert_eq(same_arg.getValueName(), Some("existing"))
    assert_eq(compatible.getFunctions().length(), 1)
    compatible.verify()
  }
}

///|
test "saturating float-to-int emits canonical LLVM IR declarations" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("sat_ir_sigs")
  let si_i32_f64 = mod.getIntrinsicDeclaration("llvm.fptosi.sat", [
    ctx.getInt32Ty(),
    ctx.getDoubleTy(),
  ])
  let ui_i64_f32 = mod.getIntrinsicDeclaration("llvm.fptoui.sat", [
    ctx.getInt64Ty(),
    ctx.getFloatTy(),
  ])
  let si_i8_f32 = mod.getIntrinsicDeclaration("llvm.fptosi.sat", [
    ctx.getInt8Ty(),
    ctx.getFloatTy(),
  ])
  let ui_i128_f64 = mod.getIntrinsicDeclaration("llvm.fptoui.sat", [
    ctx.getInt128Ty(),
    ctx.getDoubleTy(),
  ])
  mod.verify()
  inspect(
    si_i32_f64,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i32 @llvm.fptosi.sat.i32.f64(double) #0
      #|
    ),
  )
  inspect(
    ui_i64_f32,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i64 @llvm.fptoui.sat.i64.f32(float) #0
      #|
    ),
  )
  inspect(
    si_i8_f32,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i8 @llvm.fptosi.sat.i8.f32(float) #0
      #|
    ),
  )
  inspect(
    ui_i128_f64,
    content=(
      #|; Function Attrs: nocallback nocreateundeforpoison nofree nosync nounwind speculatable willreturn memory(none)
      #|declare i128 @llvm.fptoui.sat.i128.f64(double) #0
      #|
    ),
  )
}

///|
fn build_sat_fp_to_int_exec_module(
  ctx : @IR.Context,
  mod_name : String,
) -> @IR.Module raise {
  let mod = ctx.addModule(mod_name)
  let i64_ty = ctx.getInt64Ty()
  let f32_ty = ctx.getFloatTy()
  let f64_ty = ctx.getDoubleTy()
  let builder = ctx.createBuilder()

  let int_widths : Array[(&@IR.IntegerType, String)] = [
    (ctx.getInt8Ty(), "i8"),
    (ctx.getInt16Ty(), "i16"),
    (ctx.getInt32Ty(), "i32"),
    (i64_ty, "i64"),
  ]
  for (int_ty, int_suffix) in int_widths {
    for (fp_ty, fp_suffix) in [(f32_ty as &@IR.Type, "f32"), (f64_ty, "f64")] {
      for
        (name, short, is_signed) in [
          ("llvm.fptosi.sat", "si", true),
          ("llvm.fptoui.sat", "ui", false),
        ] {
        let intrinsic = mod.getIntrinsicDeclaration(name, [int_ty, fp_ty])
        // Pass Double across JIT ABI, truncating to float in IR when testing f32.
        let f = mod.addFunction(
          ctx.getFunctionType(i64_ty, [f64_ty]),
          "sat_" + short + "_" + int_suffix + "_" + fp_suffix,
        )
        guard f.getArg(0) is Some(input) else { fail("missing arg") }
        builder.setInsertPoint(f.addBasicBlock(name="entry"))
        let fp_val : &@IR.Value = if fp_suffix == "f32" {
          builder.createFPTrunc(input, f32_ty)
        } else {
          input
        }
        let converted = builder.createCall(intrinsic, [fp_val])
        let widened : &@IR.Value = if int_ty.getBitWidth() < 64 {
          if is_signed {
            builder.createSExt(converted, i64_ty)
          } else {
            builder.createZExt(converted, i64_ty)
          }
        } else {
          converted
        }
        builder.createRet(widened) |> ignore
      }
    }
  }
  mod
}

///|
fn assert_sat_fp_to_int_jit_results(mod : @IR.Module) -> Unit raise {
  let jit = @JIT.LLJIT::host()
  jit.addModule(mod)
  let nan = 0.0 / 0.0
  let pos_inf = 1.0 / 0.0
  let neg_inf = -1.0 / 0.0

  for fp_suffix in ["f32", "f64"] {
    let si_i8 : FuncRef[(Double) -> Int64] = jit
      .lookup("sat_si_i8_" + fp_suffix)
      .unsafeToFuncRef()
    assert_eq(si_i8(42.9), 42L)
    assert_eq(si_i8(-42.9), -42L)
    assert_eq(si_i8(1000.0), 127L)
    assert_eq(si_i8(-1000.0), -128L)
    assert_eq(si_i8(pos_inf), 127L)
    assert_eq(si_i8(neg_inf), -128L)
    assert_eq(si_i8(nan), 0L)

    let ui_i8 : FuncRef[(Double) -> UInt64] = jit
      .lookup("sat_ui_i8_" + fp_suffix)
      .unsafeToFuncRef()
    assert_eq(ui_i8(42.9), 42UL)
    assert_eq(ui_i8(-1.0), 0UL)
    assert_eq(ui_i8(1000.0), 255UL)
    assert_eq(ui_i8(pos_inf), 255UL)
    assert_eq(ui_i8(neg_inf), 0UL)
    assert_eq(ui_i8(nan), 0UL)

    let si_i16 : FuncRef[(Double) -> Int64] = jit
      .lookup("sat_si_i16_" + fp_suffix)
      .unsafeToFuncRef()
    assert_eq(si_i16(1234.5), 1234L)
    assert_eq(si_i16(100000.0), 32767L)
    assert_eq(si_i16(-100000.0), -32768L)
    assert_eq(si_i16(nan), 0L)

    let ui_i16 : FuncRef[(Double) -> UInt64] = jit
      .lookup("sat_ui_i16_" + fp_suffix)
      .unsafeToFuncRef()
    assert_eq(ui_i16(1234.5), 1234UL)
    assert_eq(ui_i16(-5.0), 0UL)
    assert_eq(ui_i16(100000.0), 65535UL)
    assert_eq(ui_i16(nan), 0UL)

    let si_i32 : FuncRef[(Double) -> Int64] = jit
      .lookup("sat_si_i32_" + fp_suffix)
      .unsafeToFuncRef()
    assert_eq(si_i32(123456.75), 123456L)
    assert_eq(si_i32(-123456.75), -123456L)
    assert_eq(si_i32(1.0e20), 2147483647L)
    assert_eq(si_i32(-1.0e20), -2147483648L)
    assert_eq(si_i32(pos_inf), 2147483647L)
    assert_eq(si_i32(neg_inf), -2147483648L)
    assert_eq(si_i32(nan), 0L)

    let ui_i32 : FuncRef[(Double) -> UInt64] = jit
      .lookup("sat_ui_i32_" + fp_suffix)
      .unsafeToFuncRef()
    assert_eq(ui_i32(123456.75), 123456UL)
    assert_eq(ui_i32(-10.0), 0UL)
    assert_eq(ui_i32(1.0e20), 4294967295UL)
    assert_eq(ui_i32(pos_inf), 4294967295UL)
    assert_eq(ui_i32(neg_inf), 0UL)
    assert_eq(ui_i32(nan), 0UL)

    let si_i64 : FuncRef[(Double) -> Int64] = jit
      .lookup("sat_si_i64_" + fp_suffix)
      .unsafeToFuncRef()
    assert_eq(si_i64(42.5), 42L)
    assert_eq(si_i64(-42.5), -42L)
    assert_eq(si_i64(1.0e30), 9223372036854775807L)
    assert_eq(si_i64(-1.0e30), -9223372036854775808L)
    assert_eq(si_i64(pos_inf), 9223372036854775807L)
    assert_eq(si_i64(neg_inf), -9223372036854775808L)
    assert_eq(si_i64(nan), 0L)

    let ui_i64 : FuncRef[(Double) -> UInt64] = jit
      .lookup("sat_ui_i64_" + fp_suffix)
      .unsafeToFuncRef()
    assert_eq(ui_i64(42.5), 42UL)
    assert_eq(ui_i64(-0.5), 0UL)
    assert_eq(ui_i64(1.0e30), 18446744073709551615UL)
    assert_eq(ui_i64(pos_inf), 18446744073709551615UL)
    assert_eq(ui_i64(neg_inf), 0UL)
    assert_eq(ui_i64(nan), 0UL)
  }

  jit.close()
}

///|
test "saturating float-to-int intrinsics execute across i8..i64 from f32/f64 unoptimized and under default<O2>" {
  let ctx = @IR.Context::new()
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())

  let unopt = build_sat_fp_to_int_exec_module(ctx, "sat_exec_unopt")
  machine.configureModule(unopt)
  unopt.verify()
  machine.emitObjectToFile(unopt, "/tmp/llvm-mbt-sat-fp-to-int-unopt-test.o")

  let optimized = unopt.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()
  machine.emitObjectToFile(optimized, "/tmp/llvm-mbt-sat-fp-to-int-o2-test.o")

  assert_sat_fp_to_int_jit_results(unopt)
  assert_sat_fp_to_int_jit_results(optimized)
}

///|
test "default<O2> constant-folds saturating float-to-int intrinsics including saturation and NaN" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("sat_const_fold")
  let machine = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())
  machine.configureModule(mod)
  let builder = ctx.createBuilder()

  let i8_ty = ctx.getInt8Ty()
  let i32_ty = ctx.getInt32Ty()
  let f64_ty = ctx.getDoubleTy()
  let si8 = mod.getIntrinsicDeclaration("llvm.fptosi.sat", [i8_ty, f64_ty])
  let ui32 = mod.getIntrinsicDeclaration("llvm.fptoui.sat", [i32_ty, f64_ty])

  let f_hi = mod.addFunction(ctx.getFunctionType(i8_ty, []), "fold_si8_hi")
  builder.setInsertPoint(f_hi.addBasicBlock())
  builder.createRet(builder.createCall(si8, [ctx.getConstDouble(999.0)]))
  |> ignore

  let f_lo = mod.addFunction(ctx.getFunctionType(i8_ty, []), "fold_si8_lo")
  builder.setInsertPoint(f_lo.addBasicBlock())
  builder.createRet(builder.createCall(si8, [ctx.getConstDouble(-999.0)]))
  |> ignore

  let f_neg = mod.addFunction(ctx.getFunctionType(i32_ty, []), "fold_ui32_neg")
  builder.setInsertPoint(f_neg.addBasicBlock())
  builder.createRet(builder.createCall(ui32, [ctx.getConstDouble(-42.0)]))
  |> ignore

  let f_nan = mod.addFunction(ctx.getFunctionType(i32_ty, []), "fold_ui32_nan")
  builder.setInsertPoint(f_nan.addBasicBlock())
  builder.createRet(builder.createCall(ui32, [ctx.getConstDouble(0.0 / 0.0)]))
  |> ignore

  mod.verify()
  let optimized = mod.runPasses("default<O2>", targetMachine=machine)
  optimized.verify()

  guard optimized.getFunction("fold_si8_hi") is Some(opt_hi) else {
    fail("missing fold_si8_hi")
  }
  guard optimized.getFunction("fold_si8_lo") is Some(opt_lo) else {
    fail("missing fold_si8_lo")
  }
  guard optimized.getFunction("fold_ui32_neg") is Some(opt_neg) else {
    fail("missing fold_ui32_neg")
  }
  guard optimized.getFunction("fold_ui32_nan") is Some(opt_nan) else {
    fail("missing fold_ui32_nan")
  }
  assert_true(opt_hi.to_string().contains("ret i8 127"))
  assert_true(opt_lo.to_string().contains("ret i8 -128"))
  assert_true(opt_neg.to_string().contains("ret i32 0"))
  assert_true(opt_nan.to_string().contains("ret i32 0"))
}
