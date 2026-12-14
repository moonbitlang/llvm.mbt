///|
using @IR {type Linkage, type StringError, type UnnamedAddr}

///|
fn[T] assert_contains_nul(f : () -> T raise) -> Unit raise {
  try f() catch {
    error => assert_true(error is StringError::ContainsNul)
  } noraise {
    _ => fail("expected StringError::ContainsNul")
  }
}

///|
fn same_linkage(expected : Linkage, actual : Linkage) -> Bool {
  match expected {
    ExternalLinkage => actual is ExternalLinkage
    AvailableExternallyLinkage => actual is AvailableExternallyLinkage
    LinkOnceAnyLinkage => actual is LinkOnceAnyLinkage
    LinkOnceODRLinkage => actual is LinkOnceODRLinkage
    LinkOnceODRAutoHideLinkage => actual is LinkOnceODRAutoHideLinkage
    WeakAnyLinkage => actual is WeakAnyLinkage
    WeakODRLinkage => actual is WeakODRLinkage
    AppendingLinkage => actual is AppendingLinkage
    InternalLinkage => actual is InternalLinkage
    PrivateLinkage => actual is PrivateLinkage
    DLLImportLinkage => actual is DLLImportLinkage
    DLLExportLinkage => actual is DLLExportLinkage
    ExternalWeakLinkage => actual is ExternalWeakLinkage
    GhostLinkage => actual is GhostLinkage
    CommonLinkage => actual is CommonLinkage
    LinkerPrivateLinkage => actual is LinkerPrivateLinkage
    LinkerPrivateWeakLinkage => actual is LinkerPrivateWeakLinkage
  }
}

///|
fn linkage_name(linkage : Linkage) -> String {
  match linkage {
    ExternalLinkage => "ExternalLinkage"
    AvailableExternallyLinkage => "AvailableExternallyLinkage"
    LinkOnceAnyLinkage => "LinkOnceAnyLinkage"
    LinkOnceODRLinkage => "LinkOnceODRLinkage"
    LinkOnceODRAutoHideLinkage => "LinkOnceODRAutoHideLinkage"
    WeakAnyLinkage => "WeakAnyLinkage"
    WeakODRLinkage => "WeakODRLinkage"
    AppendingLinkage => "AppendingLinkage"
    InternalLinkage => "InternalLinkage"
    PrivateLinkage => "PrivateLinkage"
    DLLImportLinkage => "DLLImportLinkage"
    DLLExportLinkage => "DLLExportLinkage"
    ExternalWeakLinkage => "ExternalWeakLinkage"
    GhostLinkage => "GhostLinkage"
    CommonLinkage => "CommonLinkage"
    LinkerPrivateLinkage => "LinkerPrivateLinkage"
    LinkerPrivateWeakLinkage => "LinkerPrivateWeakLinkage"
  }
}

///|
fn expected_linkage_after_set(linkage : Linkage) -> Linkage {
  match linkage {
    LinkOnceODRAutoHideLinkage => @IR.LinkOnceODRLinkage
    GhostLinkage => @IR.ExternalWeakLinkage
    DLLImportLinkage => @IR.PrivateLinkage
    DLLExportLinkage => @IR.PrivateLinkage
    LinkerPrivateLinkage => @IR.PrivateLinkage
    LinkerPrivateWeakLinkage => @IR.PrivateLinkage
    _ => linkage
  }
}

///|
fn same_unnamed_addr(expected : UnnamedAddr, actual : UnnamedAddr) -> Bool {
  match expected {
    NoUnnamedAddr => actual is NoUnnamedAddr
    Local => actual is Local
    Global => actual is Global
  }
}

///|
test "GlobalVariable basic behavior" {
  let context = Context::new()
  let mod = context.addModule("global_variable")
  let i32_type = context.getInt32Ty()
  let initial_value = context.getConstInt32(42)
  let global = mod.addGlobalVariable(
    i32_type,
    "answer",
    initializer=initial_value,
  )
  inspect(
    global,
    content=(
      #|@answer = global i32 42
    ),
  )
  debug_inspect(
    global.getValueName(),
    content=(
      #|Some("answer")
    ),
  )
  assert_true(global.asValueEnum() is GlobalVariable(_))
  assert_true(global.asGlobalEnum() is GlobalVariable(_))
  assert_true(global.getLinkage() is ExternalLinkage)
  assert_true(global.getUnnamedAddr() is NoUnnamedAddr)
}

///|
test "GlobalValue linkage round trip and normalization" {
  let context = Context::new()
  let mod = context.addModule("global_linkage")
  let global = mod.addGlobalVariable(context.getInt32Ty(), "value")
  let linkages = [
    @IR.ExternalLinkage,
    @IR.AvailableExternallyLinkage,
    @IR.LinkOnceAnyLinkage,
    @IR.LinkOnceODRLinkage,
    @IR.LinkOnceODRAutoHideLinkage,
    @IR.WeakAnyLinkage,
    @IR.WeakODRLinkage,
    @IR.AppendingLinkage,
    @IR.InternalLinkage,
    @IR.PrivateLinkage,
    @IR.DLLImportLinkage,
    @IR.DLLExportLinkage,
    @IR.ExternalWeakLinkage,
    @IR.GhostLinkage,
    @IR.CommonLinkage,
    @IR.LinkerPrivateLinkage,
    @IR.LinkerPrivateWeakLinkage,
  ]
  for linkage in linkages {
    global.setLinkage(linkage)
    let actual = global.getLinkage()
    let expected = expected_linkage_after_set(linkage)
    assert_true(
      same_linkage(expected, actual),
      msg="\{linkage_name(linkage)} -> \{linkage_name(actual)}",
    )
  }
}

///|
test "GlobalValue unnamed address round trip and removal" {
  let context = Context::new()
  let mod = context.addModule("global_unnamed_address")
  let global = mod.addGlobalVariable(context.getInt32Ty(), "value")
  let unnamed_addresses = [@IR.NoUnnamedAddr, @IR.Local, @IR.Global]
  for unnamed_address in unnamed_addresses {
    global.setUnnamedAddr(unnamed_address)
    assert_true(same_unnamed_addr(unnamed_address, global.getUnnamedAddr()))
  }
  global.removeUnnamedAddr()
  assert_true(global.getUnnamedAddr() is NoUnnamedAddr)
}

///|
test "GlobalValue name round trip" {
  let context = Context::new()
  let mod = context.addModule("global_name")
  let global = mod.addGlobalVariable(context.getInt32Ty(), "original")
  global.setValueName("renamed")
  debug_inspect(
    global.getValueName(),
    content=(
      #|Some("renamed")
    ),
  )
  global.setValueName("")
  assert_true(global.getValueName() is None)
}

///|
test "GlobalValue names reject embedded NUL" {
  let context = Context::new()
  let mod = context.addModule("global_name_error")
  let i32_type = context.getInt32Ty()
  let value = context.getConstInt32(1)
  let invalid_name = "invalid\u{0000}name"
  assert_contains_nul(() => mod.addGlobalVariable(i32_type, invalid_name))
  assert_contains_nul(() => mod.addGlobalConstant(i32_type, invalid_name, value))
  let global = mod.addGlobalVariable(i32_type, "valid")
  assert_contains_nul(() => global.setValueName(invalid_name))
}

///|
test "GlobalConstant basic behavior" {
  let context = Context::new()
  let mod = context.addModule("global_constant")
  let i32_type = context.getInt32Ty()
  let value = context.getConstInt32(7)
  let global = mod.addGlobalConstant(i32_type, "limit", value)
  inspect(
    global,
    content=(
      #|@limit = constant i32 7
    ),
  )
  debug_inspect(
    global.getValueName(),
    content=(
      #|Some("limit")
    ),
  )
  assert_true(global.asValueEnum() is GlobalConstant(_))
  assert_true(global.asGlobalEnum() is GlobalConstant(_))
  assert_true(global.getLinkage() is ExternalLinkage)
  assert_eq(global.getVisibility(), @IR.DefaultVisibility)
  assert_true(global.getUnnamedAddr() is NoUnnamedAddr)
}

///|
test "GlobalValue visibility round trip and IR printing for all global kinds" {
  let context = @IR.Context::new()
  let mod = context.addModule("global_visibility")
  let i32_type = context.getInt32Ty()
  let zero = context.getConstInt32(0)
  let fn_type = context.getFunctionType(context.getVoidTy(), [])

  let fn_decl = mod.addFunction(fn_type, "ext_fn")
  let fn_def = mod.addFunction(fn_type, "def_fn")
  let entry = fn_def.addBasicBlock(name="entry")
  let builder = context.createBuilder()
  builder.setInsertPoint(entry)
  builder.createRetVoid() |> ignore

  let gv_decl = mod.addGlobalVariable(i32_type, "ext_var")
  let gv_def = mod.addGlobalVariable(i32_type, "def_var", initializer=zero)
  let gc_decl = mod.declareGlobalConstant(i32_type, "ext_const")
  let gc_def = mod.addGlobalConstant(i32_type, "def_const", zero)

  let globals : Array[&@IR.GlobalValue] = [
    fn_decl, fn_def, gv_decl, gv_def, gc_decl, gc_def,
  ]
  for g in globals {
    assert_eq(g.getVisibility(), @IR.DefaultVisibility)
  }

  // HiddenVisibility on all GlobalValue kinds (declarations and definitions)
  for g in globals {
    g.setVisibility(@IR.HiddenVisibility)
    assert_eq(g.getVisibility(), @IR.HiddenVisibility)
  }
  inspect(fn_decl, content="declare hidden void @ext_fn()\n")
  inspect(
    fn_def,
    content=(
      #|define hidden void @def_fn() {
      #|entry:
      #|  ret void
      #|}
      #|
    ),
  )
  inspect(gv_decl, content="@ext_var = external hidden global i32")
  inspect(gv_def, content="@def_var = hidden global i32 0")
  inspect(gc_decl, content="@ext_const = external hidden constant i32")
  inspect(gc_def, content="@def_const = hidden constant i32 0")
  mod.verify()

  // ProtectedVisibility on all GlobalValue kinds
  for g in globals {
    g.setVisibility(@IR.ProtectedVisibility)
    assert_eq(g.getVisibility(), @IR.ProtectedVisibility)
  }
  inspect(fn_decl, content="declare protected void @ext_fn()\n")
  inspect(
    fn_def,
    content=(
      #|define protected void @def_fn() {
      #|entry:
      #|  ret void
      #|}
      #|
    ),
  )
  inspect(gv_decl, content="@ext_var = external protected global i32")
  inspect(gv_def, content="@def_var = protected global i32 0")
  inspect(gc_decl, content="@ext_const = external protected constant i32")
  inspect(gc_def, content="@def_const = protected constant i32 0")
  mod.verify()

  // Back to DefaultVisibility omits visibility token in IR
  for g in globals {
    g.setVisibility(@IR.DefaultVisibility)
    assert_eq(g.getVisibility(), @IR.DefaultVisibility)
  }
  inspect(fn_decl, content="declare dso_local void @ext_fn()\n")
  inspect(gv_def, content="@def_var = dso_local global i32 0")
  inspect(gc_def, content="@def_const = dso_local constant i32 0")
  mod.verify()
}

///|
test "GlobalValue linkonce_odr hidden combination verifies and prints" {
  let context = @IR.Context::new()
  let mod = context.addModule("linkonce_odr_hidden")
  let i64_type = context.getInt64Ty()
  let fn_type = context.getFunctionType(i64_type, [])

  let f = mod.addFunction(fn_type, "_Ru0_test_fn")
  let entry = f.addBasicBlock(name="entry")
  let builder = context.createBuilder()
  builder.setInsertPoint(entry)
  builder.createRet(context.getConstInt64(7)) |> ignore
  f.setLinkage(@IR.LinkOnceODRLinkage)
  f.setVisibility(@IR.HiddenVisibility)

  let gv = mod.addGlobalVariable(
    i64_type,
    "_Ru0_test_var",
    initializer=context.getConstInt64(1),
  )
  gv.setLinkage(@IR.LinkOnceODRLinkage)
  gv.setVisibility(@IR.HiddenVisibility)

  let gc = mod.addGlobalConstant(
    i64_type,
    "_Ru0_test_desc",
    context.getConstInt64(2),
  )
  gc.setLinkage(@IR.LinkOnceODRLinkage)
  gc.setVisibility(@IR.HiddenVisibility)

  assert_eq(f.getVisibility(), @IR.HiddenVisibility)
  assert_eq(gv.getVisibility(), @IR.HiddenVisibility)
  assert_eq(gc.getVisibility(), @IR.HiddenVisibility)

  inspect(
    f,
    content=(
      #|define linkonce_odr hidden i64 @_Ru0_test_fn() {
      #|entry:
      #|  ret i64 7
      #|}
      #|
    ),
  )
  inspect(gv, content="@_Ru0_test_var = linkonce_odr hidden global i64 1")
  inspect(gc, content="@_Ru0_test_desc = linkonce_odr hidden constant i64 2")
  mod.verify()
}

///|
test "GlobalValue visibility resets to default when switching to local linkage" {
  let context = @IR.Context::new()
  let i32_type = context.getInt32Ty()
  let zero = context.getConstInt32(0)
  let fn_type = context.getFunctionType(context.getVoidTy(), [])

  for linkage in [@IR.InternalLinkage, @IR.PrivateLinkage] {
    for vis in [@IR.HiddenVisibility, @IR.ProtectedVisibility] {
      let mod = context.addModule("vis_reset_on_local")
      let f = mod.addFunction(fn_type, "local_fn")
      let builder = context.createBuilder()
      builder.setInsertPoint(f.addBasicBlock(name="entry"))
      builder.createRetVoid() |> ignore
      let gv = mod.addGlobalVariable(i32_type, "local_gv", initializer=zero)
      let gc = mod.addGlobalConstant(i32_type, "local_gc", zero)

      let globals : Array[&@IR.GlobalValue] = [f, gv, gc]
      for g in globals {
        g.setVisibility(vis)
        assert_eq(g.getVisibility(), vis)
        g.setLinkage(linkage)
        assert_eq(g.getVisibility(), @IR.DefaultVisibility)
      }
      assert_true(!f.to_string().contains("hidden"))
      assert_true(!f.to_string().contains("protected"))
      assert_true(!gv.to_string().contains("hidden"))
      assert_true(!gv.to_string().contains("protected"))
      assert_true(!gc.to_string().contains("hidden"))
      assert_true(!gc.to_string().contains("protected"))
      mod.verify()
    }
  }
}

///|
test "GlobalValue visibility Eq and Debug" {
  assert_eq(@IR.DefaultVisibility, @IR.DefaultVisibility)
  assert_eq(@IR.HiddenVisibility, @IR.HiddenVisibility)
  assert_eq(@IR.ProtectedVisibility, @IR.ProtectedVisibility)
  assert_true(@IR.DefaultVisibility != @IR.HiddenVisibility)
  assert_true(@IR.HiddenVisibility != @IR.ProtectedVisibility)
  assert_true(@IR.DefaultVisibility != @IR.ProtectedVisibility)
  debug_inspect(@IR.DefaultVisibility, content="DefaultVisibility")
  debug_inspect(@IR.HiddenVisibility, content="HiddenVisibility")
  debug_inspect(@IR.ProtectedVisibility, content="ProtectedVisibility")
}

///|
test "GlobalValue declaration with local linkage and visibility fails verification" {
  let context = @IR.Context::new()
  let mod = context.addModule("decl_local_vis")
  let fn_type = context.getFunctionType(context.getVoidTy(), [])
  let f = mod.addFunction(fn_type, "decl_only")
  f.setLinkage(@IR.InternalLinkage)
  f.setVisibility(@IR.HiddenVisibility)
  try mod.verify() catch {
    @IR.VerificationError(message) =>
      assert_true(
        message.contains("doesn't have external or weak linkage"),
        msg="unexpected verifier message: \{message}",
      )
  } noraise {
    _ => fail("expected verifier error for local-linkage declaration")
  }
}

///|
test "GlobalValue::isDeclaration distinguishes declarations and definitions" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("is_declaration")
  let i32_ty = ctx.getInt32Ty()
  let fty = ctx.getFunctionType(ctx.getVoidTy(), [])

  let func = mod.addFunction(fty, "work")
  inspect(func.isDeclaration(), content="true")
  let func_gv : &@IR.GlobalValue = func
  inspect(func_gv.isDeclaration(), content="true")
  let bb = func.addBasicBlock(name="entry")
  let builder = ctx.createBuilder()
  builder.setInsertPoint(bb)
  builder.createRetVoid() |> ignore
  inspect(func.isDeclaration(), content="false")
  inspect(func_gv.isDeclaration(), content="false")

  let gv_decl = mod.addGlobalVariable(i32_ty, "gv_decl")
  let gv_def = mod.addGlobalVariable(
    i32_ty,
    "gv_def",
    initializer=ctx.getConstInt32(1),
  )
  inspect(gv_decl.isDeclaration(), content="true")
  inspect(gv_def.isDeclaration(), content="false")

  let gc_deferred = mod.declareGlobalConstant(i32_ty, "gc_deferred")
  inspect(gc_deferred.isDeclaration(), content="true")
  gc_deferred.setInitializer(ctx.getConstInt32(2))
  inspect(gc_deferred.isDeclaration(), content="false")

  let gc_def = mod.addGlobalConstant(i32_ty, "gc_def", ctx.getConstInt32(3))
  inspect(gc_def.isDeclaration(), content="false")
  mod.verify()
}

///|
test "Module::getGlobals and Module::getGlobal enumerate and classify globals" {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("module_globals")
  inspect(mod.getGlobals().length(), content="0")
  inspect(mod.getGlobal("missing") is None, content="true")

  let i32_ty = ctx.getInt32Ty()
  // Functions must not appear in getGlobals or getGlobal.
  mod.addFunction(ctx.getFunctionType(ctx.getVoidTy(), []), "only_func")
  |> ignore
  inspect(mod.getGlobals().length(), content="0")
  inspect(mod.getGlobal("only_func") is None, content="true")

  mod.addGlobalVariable(i32_ty, "var_decl") |> ignore
  mod.addGlobalConstant(i32_ty, "const_def", ctx.getConstInt32(42)) |> ignore
  mod.addGlobalVariable(i32_ty, "var_def", initializer=ctx.getConstInt32(9))
  |> ignore
  mod.declareGlobalConstant(i32_ty, "const_decl") |> ignore

  let globals = mod.getGlobals()
  inspect(globals.length(), content="4")

  assert_eq(@IR.Value::getValueName(globals[0]), Some("var_decl"))
  assert_true(globals[0].asGlobalEnum() is @IR.GlobalVariable(_))
  assert_true(globals[0].isDeclaration())

  assert_eq(@IR.Value::getValueName(globals[1]), Some("const_def"))
  assert_true(globals[1].asGlobalEnum() is @IR.GlobalConstant(_))
  assert_false(globals[1].isDeclaration())

  assert_eq(@IR.Value::getValueName(globals[2]), Some("var_def"))
  assert_true(globals[2].asGlobalEnum() is @IR.GlobalVariable(_))
  assert_false(globals[2].isDeclaration())

  assert_eq(@IR.Value::getValueName(globals[3]), Some("const_decl"))
  assert_true(globals[3].asGlobalEnum() is @IR.GlobalConstant(_))
  assert_true(globals[3].isDeclaration())

  guard mod.getGlobal("const_def") is Some(looked_up) else {
    fail("expected const_def from getGlobal")
  }
  assert_true(looked_up.asGlobalEnum() is @IR.GlobalConstant(_))
  looked_up.setLinkage(@IR.InternalLinkage)
  assert_true(globals[1].getLinkage() is @IR.InternalLinkage)
  mod.verify()
}
