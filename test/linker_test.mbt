///|
fn make_add_one_module(
  ctx : @IR.Context,
  mod_name : String,
  linkage : @IR.Linkage,
  visibility : @IR.Visibility,
) -> @IR.Module raise {
  let mod = ctx.addModule(mod_name)
  let i64_ty = ctx.getInt64Ty()
  let fty = ctx.getFunctionType(i64_ty, [i64_ty])
  let func = mod.addFunction(fty, "add_one", linkage~)
  func.setVisibility(visibility)
  guard func.getArg(0) is Some(arg) else { fail("missing arg 0") }
  let entry = func.addBasicBlock(name="entry")
  let builder = ctx.createBuilder()
  builder.setInsertPoint(entry)
  let res = builder.createAdd(arg, ctx.getConstInt64(1), name="inc")
  builder.createRet(res) |> ignore
  mod.verify()
  mod
}

///|
fn make_caller_module(ctx : @IR.Context, mod_name : String) -> @IR.Module raise {
  let mod = ctx.addModule(mod_name)
  let i64_ty = ctx.getInt64Ty()
  let fty = ctx.getFunctionType(i64_ty, [i64_ty])
  let decl = mod.addFunction(fty, "add_one")
  let entry_fn = mod.addFunction(fty, "entry", linkage=@IR.ExternalLinkage)
  entry_fn.setVisibility(@IR.DefaultVisibility)
  guard entry_fn.getArg(0) is Some(arg) else { fail("missing entry arg 0") }
  let entry_bb = entry_fn.addBasicBlock(name="entry")
  let builder = ctx.createBuilder()
  builder.setInsertPoint(entry_bb)
  let res = builder.createCall(decl, [arg], name="res")
  builder.createRet(res) |> ignore
  mod.verify()
  mod
}

///|
test "linkBitcodeFromBytes links bitcode stream directly into destination" {
  let src_ctx = @IR.Context::new()
  let src = make_add_one_module(
    src_ctx,
    "helper_bytes",
    @IR.ExternalLinkage,
    @IR.DefaultVisibility,
  )
  let bitcode = src.writeBitCodeToBytes()
  let dest_ctx = @IR.Context::new()
  let dest = make_caller_module(dest_ctx, "caller_bytes")
  guard dest.getFunction("add_one") is Some(before_decl) else {
    fail("expected add_one declaration")
  }
  inspect(before_decl.isDeclaration(), content="true")
  dest.linkBitcodeFromBytes(bitcode)
  dest.verify()
  guard dest.getFunction("add_one") is Some(after_def) else {
    fail("expected add_one definition after linking")
  }
  inspect(after_def.isDeclaration(), content="false")
  inspect(dest.getFunction("entry") is Some(_), content="true")
}

///|
test "linkBitcodeFromFile links bitcode file and reports file/parse/link errors" {
  let bc_path = "/tmp/llvm-mbt-link-helper-test.bc"
  let src_ctx = @IR.Context::new()
  let src = make_add_one_module(
    src_ctx,
    "helper_file",
    @IR.ExternalLinkage,
    @IR.DefaultVisibility,
  )
  src.writeBitCodeToFile(bc_path)

  let dest_ctx = @IR.Context::new()
  let dest = make_caller_module(dest_ctx, "caller_file")
  dest.linkBitcodeFromFile(bc_path)
  dest.verify()
  guard dest.getFunction("add_one") is Some(linked) else {
    fail("expected add_one after linkBitcodeFromFile")
  }
  inspect(linked.isDeclaration(), content="false")

  // Linking the same strong definition a second time must fail with LinkFailed.
  try dest.linkBitcodeFromFile(bc_path) catch {
    @IR.LinkError::LinkFailed(message) => assert_false(message.is_empty())
    _ => fail("expected LinkError::LinkFailed on duplicate strong symbol")
  } noraise {
    _ => fail("expected duplicate strong symbol link failure")
  }

  // Embedded NUL path -> ContainsNul.
  let clean_dest = dest_ctx.addModule("clean_file_err")
  try clean_dest.linkBitcodeFromFile("bad\u0000link.bc") catch {
    @IR.StringError::ContainsNul => ()
    _ => fail("expected StringError::ContainsNul")
  } noraise {
    _ => fail("expected ContainsNul")
  }

  // Missing file -> ReadFailed.
  try
    clean_dest.linkBitcodeFromFile("/dev/null/llvm-mbt-missing-link.bc")
  catch {
    @IR.BitcodeError::ReadFailed(message) => assert_false(message.is_empty())
    _ => fail("expected BitcodeError::ReadFailed")
  } noraise {
    _ => fail("expected ReadFailed")
  }

  // Corrupt bitcode bytes -> ParseFailed.
  try clean_dest.linkBitcodeFromBytes(b"not bitcode") catch {
    @IR.BitcodeError::ParseFailed(message) => assert_false(message.is_empty())
    _ => fail("expected BitcodeError::ParseFailed")
  } noraise {
    _ => fail("expected ParseFailed")
  }

  // Real non-bitcode file -> ParseFailed.
  let non_bc_path = "/tmp/llvm-mbt-link-not-bitcode-test.o"
  let tm = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())
  let dummy = dest_ctx.addModule("dummy_obj")
  tm.configureModule(dummy)
  dummy.verify()
  tm.emitObjectToFile(dummy, non_bc_path)
  try clean_dest.linkBitcodeFromFile(non_bc_path) catch {
    @IR.BitcodeError::ParseFailed(message) => assert_false(message.is_empty())
    _ => fail("expected BitcodeError::ParseFailed for object file")
  } noraise {
    _ => fail("expected ParseFailed for object file")
  }
}

///|
test "linkFrom rejects conflicting module flags and handles self-linking safely" {
  let ctx = @IR.Context::new()
  let mod_a = ctx.addModule("flag_a")
  mod_a.addModuleFlag(@IR.Error, "runa.abi", ctx.getMDString("v1"))
  let mod_b = ctx.addModule("flag_b")
  mod_b.addModuleFlag(@IR.Error, "runa.abi", ctx.getMDString("v2"))
  try mod_a.linkFrom(mod_b) catch {
    @IR.LinkError::LinkFailed(message) => assert_false(message.is_empty())
    _ => fail("expected LinkError::LinkFailed on conflicting module flags")
  } noraise {
    _ => fail("expected module flag conflict link failure")
  }
  mod_b.verify()

  // Self-linking a module with a strong definition clones first and reports
  // LinkFailed cleanly without aliasing or destroying the module.
  let self_mod = make_add_one_module(
    ctx,
    "self_link",
    @IR.ExternalLinkage,
    @IR.DefaultVisibility,
  )
  try self_mod.linkFrom(self_mod) catch {
    @IR.LinkError::LinkFailed(message) => assert_false(message.is_empty())
    _ => fail("expected LinkError::LinkFailed when self-linking strong symbol")
  } noraise {
    _ => fail("expected LinkFailed on self-link")
  }
}

///|
test "linkFrom preserves source module and wrappers on both success and failure" {
  let ctx = @IR.Context::new()
  let src = make_add_one_module(
    ctx,
    "preserved_src",
    @IR.ExternalLinkage,
    @IR.DefaultVisibility,
  )
  let src_global = src.addGlobalVariable(
    ctx.getInt32Ty(),
    "src_counter",
    initializer=ctx.getConstInt32(11),
  )
  guard src.getFunction("add_one") is Some(src_func) else {
    fail("missing src add_one")
  }
  let src_ir_before = src.to_string()

  let dest = make_caller_module(ctx, "preserved_dest")
  dest.linkFrom(src)
  dest.verify()

  // Source module and pre-existing wrappers must remain completely valid.
  src.verify()
  assert_eq(src.to_string(), src_ir_before)
  assert_false(src_func.isDeclaration())
  assert_false(src_global.isDeclaration())
  assert_eq(src_func.getName(), Some("add_one"))
  assert_eq(src_global.getValueName(), Some("src_counter"))
  assert_true(dest.getGlobal("src_counter") is Some(_))

  // Linking `src` again into a second destination works because `src` was cloned.
  let dest2 = make_caller_module(ctx, "preserved_dest2")
  dest2.linkFrom(src)
  dest2.verify()

  // Duplicate strong symbol error on `dest` still leaves `src` completely valid.
  try dest.linkFrom(src) catch {
    @IR.LinkError::LinkFailed(message) => assert_false(message.is_empty())
    _ => fail("expected LinkError::LinkFailed")
  } noraise {
    _ => fail("expected duplicate strong symbol failure")
  }
  src.verify()
  assert_eq(src.to_string(), src_ir_before)
}

///|
test "linkFrom rejects modules from different contexts without mutating either" {
  let ctx1 = @IR.Context::new()
  let ctx2 = @IR.Context::new()
  let dest = make_caller_module(ctx1, "dest_ctx1")
  let src = make_add_one_module(
    ctx2,
    "src_ctx2",
    @IR.ExternalLinkage,
    @IR.DefaultVisibility,
  )
  let dest_before = dest.to_string()
  let src_before = src.to_string()
  try dest.linkFrom(src) catch {
    @IR.LinkError::LinkContextMismatch => ()
    _ => fail("expected LinkError::LinkContextMismatch")
  } noraise {
    _ => fail("expected LinkContextMismatch")
  }
  assert_eq(dest.to_string(), dest_before)
  assert_eq(src.to_string(), src_before)
  dest.verify()
  src.verify()
}

///|
test "linkBitcodeFromBytes reports duplicate strong symbol diagnostics" {
  let ctx = @IR.Context::new()
  let mod_a = make_add_one_module(
    ctx,
    "dup_a",
    @IR.ExternalLinkage,
    @IR.DefaultVisibility,
  )
  let mod_b = make_add_one_module(
    ctx,
    "dup_b",
    @IR.ExternalLinkage,
    @IR.DefaultVisibility,
  )
  try mod_a.linkBitcodeFromBytes(mod_b.writeBitCodeToBytes()) catch {
    @IR.LinkError::LinkFailed(message) => {
      assert_false(message.is_empty())
      assert_true(message.contains("add_one"))
    }
    _ => fail("expected LinkError::LinkFailed")
  } noraise {
    _ => fail("expected duplicate symbol link failure")
  }
}

///|
fn make_module_with_odr_and_dwarf(
  ctx : @IR.Context,
  mod_name : String,
  file_name : String,
  unique_fn_name : String,
  dwarf_version : UInt32,
) -> @IR.Module raise {
  let mod = ctx.addModule(mod_name)
  mod.setSourceFileName(file_name)
  mod.addModuleFlagInt(
    @IR.Warning,
    "Debug Info Version",
    @IR.debugMetadataVersion(),
  )
  mod.addModuleFlagInt(@IR.Max, "Dwarf Version", dwarf_version)

  let dib = @IR.DIBuilder::new(mod)
  let file = dib.createFile(file_name, "/work/lto")
  dib.createCompileUnit(
    C11,
    file,
    "llvm.mbt-test",
    emissionKind=LineTablesOnly,
    splitDebugInlining=false,
  )
  |> ignore
  let i64_ty = ctx.getInt64Ty()
  let sub_ty = dib.createSubroutineType(file, [])

  // Identical linkonce_odr helper defined in both modules.
  let fty = ctx.getFunctionType(i64_ty, [i64_ty])
  let shared = mod.addFunction(
    fty,
    "shared_odr_helper",
    linkage=@IR.LinkOnceODRLinkage,
  )
  shared.setVisibility(@IR.HiddenVisibility)
  guard shared.getArg(0) is Some(arg) else { fail("missing shared arg") }
  let shared_bb = shared.addBasicBlock(name="entry")
  let builder = ctx.createBuilder()
  builder.setInsertPoint(shared_bb)
  let doubled = builder.createAdd(arg, arg, name="doubled")
  builder.createRet(doubled) |> ignore

  // Distinct function with attached DWARF subprogram & instruction location.
  let unique = mod.addFunction(fty, unique_fn_name)
  let sp = dib.createFunction(
    file,
    unique_fn_name,
    unique_fn_name,
    file,
    10,
    sub_ty,
    flags=@IR.DIFlags::new([Prototyped]),
  )
  unique.setSubprogram(sp)
  guard unique.getArg(0) is Some(uarg) else { fail("missing unique arg") }
  let ubb = unique.addBasicBlock(name="entry")
  builder.setInsertPoint(ubb)
  let loc = ctx.createDebugLocation(11, 3, sp)
  let call = builder.createCall(shared, [uarg], name="res")
  call.setDebugLoc(Some(loc))
  let ret = builder.createRet(call)
  ret.setDebugLoc(Some(loc))
  dib.finalize()
  mod.verify()
  mod
}

///|
test "linkonce_odr dedup and DWARF module flags merge cleanly across modules" {
  let ctx = @IR.Context::new()
  let mod_a = make_module_with_odr_and_dwarf(ctx, "unit_a", "a.ra", "fn_a", 4U)
  let mod_b = make_module_with_odr_and_dwarf(ctx, "unit_b", "b.ra", "fn_b", 5U)

  mod_a.linkBitcodeFromBytes(mod_b.writeBitCodeToBytes())
  mod_a.verify()

  // Exactly one shared_odr_helper should survive deduplication.
  let mut odr_count = 0
  for f in mod_a.getFunctions() {
    if f.getName() == Some("shared_odr_helper") {
      odr_count = odr_count + 1
    }
  }
  inspect(odr_count, content="1")
  inspect(mod_a.getFunction("fn_a") is Some(_), content="true")
  inspect(mod_a.getFunction("fn_b") is Some(_), content="true")

  // Debug Info Version preserved; Dwarf Version took Max(4, 5) = 5.
  assert_eq(mod_a.getDebugMetadataVersion(), @IR.debugMetadataVersion())
  guard mod_a.getModuleFlag("Dwarf Version") is Some(dwarf_flag) else {
    fail("missing Dwarf Version flag after linking")
  }
  inspect(dwarf_flag, content="i32 5")
}

///|
test "full LTO simulation: link, internalize hidden definitions, O2 inline and DCE, emit object" {
  let tm = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())

  // Module A: defines helper `add_one` (ExternalLinkage + HiddenVisibility)
  // and constant global `k_delta` (ExternalLinkage + HiddenVisibility).
  let ctx_a = @IR.Context::new()
  let mod_a = ctx_a.addModule("lto_mod_a")
  tm.configureModule(mod_a)
  let i64_ty_a = ctx_a.getInt64Ty()
  let k_delta = mod_a.addGlobalConstant(
    i64_ty_a,
    "k_delta",
    ctx_a.getConstInt64(1),
    linkage=@IR.ExternalLinkage,
  )
  k_delta.setVisibility(@IR.HiddenVisibility)
  let fty_a = ctx_a.getFunctionType(i64_ty_a, [i64_ty_a])
  let add_one = mod_a.addFunction(fty_a, "add_one", linkage=@IR.ExternalLinkage)
  add_one.setVisibility(@IR.HiddenVisibility)
  guard add_one.getArg(0) is Some(x_a) else { fail("missing add_one arg") }
  let bb_a = add_one.addBasicBlock(name="entry")
  let builder_a = ctx_a.createBuilder()
  builder_a.setInsertPoint(bb_a)
  let delta_val = builder_a.createLoad(i64_ty_a, k_delta, name="delta")
  let sum_a = builder_a.createAdd(x_a, delta_val, name="sum")
  builder_a.createRet(sum_a) |> ignore
  mod_a.verify()
  let mod_a_bc = mod_a.writeBitCodeToBytes()

  // Module B: declares `add_one`, declares an unrelated external function and
  // global (which must NOT be internalized), and defines exported `entry`.
  let ctx_b = @IR.Context::new()
  let mod_b = ctx_b.addModule("lto_mod_b")
  tm.configureModule(mod_b)
  let i64_ty_b = ctx_b.getInt64Ty()
  let fty_b = ctx_b.getFunctionType(i64_ty_b, [i64_ty_b])
  let add_one_decl = mod_b.addFunction(fty_b, "add_one")
  let ext_fn_decl = mod_b.addFunction(fty_b, "ext_unreferenced_decl")
  ignore(ext_fn_decl)
  let ext_global_decl = mod_b.addGlobalVariable(i64_ty_b, "ext_global_decl")
  ignore(ext_global_decl)

  let entry_fn = mod_b.addFunction(fty_b, "entry", linkage=@IR.ExternalLinkage)
  entry_fn.setVisibility(@IR.DefaultVisibility)
  guard entry_fn.getArg(0) is Some(x_b) else { fail("missing entry arg") }
  let bb_b = entry_fn.addBasicBlock(name="entry")
  let builder_b = ctx_b.createBuilder()
  builder_b.setInsertPoint(bb_b)
  let called = builder_b.createCall(add_one_decl, [x_b], name="res")
  builder_b.createRet(called) |> ignore
  mod_b.verify()

  // Link Module A bitcode into Module B without cloning.
  mod_b.linkBitcodeFromBytes(mod_a_bc)
  mod_b.verify()

  // Internalize all non-declaration definitions except exported `entry`.
  for func in mod_b.getFunctions() {
    if !func.isDeclaration() && func.getName() != Some("entry") {
      func.setLinkage(@IR.InternalLinkage)
    }
  }
  for gv in mod_b.getGlobals() {
    if !gv.isDeclaration() {
      gv.setLinkage(@IR.InternalLinkage)
    }
  }
  mod_b.verify()

  // Verify declarations stayed external and definitions became internal.
  guard mod_b.getFunction("ext_unreferenced_decl") is Some(ext_f) else {
    fail("missing ext_unreferenced_decl")
  }
  assert_true(ext_f.isDeclaration())
  assert_true(ext_f.getLinkage() is @IR.ExternalLinkage)
  guard mod_b.getFunction("add_one") is Some(int_add_one) else {
    fail("missing add_one before O2")
  }
  assert_true(int_add_one.getLinkage() is @IR.InternalLinkage)

  // Run full O2 pass pipeline.
  let optimized = mod_b.runPasses("default<O2>", targetMachine=tm)
  optimized.verify()

  // `add_one` and `k_delta` should be inlined/folded and dead-code eliminated.
  inspect(optimized.getFunction("add_one") is None, content="true")
  inspect(optimized.getGlobal("k_delta") is None, content="true")
  guard optimized.getFunction("entry") is Some(opt_entry) else {
    fail("missing entry after O2")
  }
  let entry_ir = opt_entry.to_string()
  assert_false(entry_ir.contains("call"))
  assert_false(entry_ir.contains("@add_one"))
  assert_true(entry_ir.contains("add"))

  // Emit native object file from the LTO-optimized module.
  tm.emitObjectToFile(optimized, "/tmp/llvm-mbt-lto-simulation-test.o")
}
