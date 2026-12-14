///|
test "in-memory bitcode snapshot is independent and non-mutating" {
  let context = @IR.Context::new()
  let mod = context.addModule("bitcode_snapshot")
  let i32_type = context.getInt32Ty()
  let function_type = context.getFunctionType(i32_type, [])
  let function = mod.addFunction(function_type, "answer")
  let entry = function.addBasicBlock(name="entry")
  let builder = context.createBuilder()
  builder.setInsertPoint(entry)
  builder.createRet(context.getConstInt32(42)) |> ignore
  let before = "\{mod}"
  let triple = mod.getTargetTriple()
  let layout = mod.getDataLayoutStr()

  let first = mod.writeBitCodeToBytes()
  let second = mod.writeBitCodeToBytes()

  inspect(first.length() > 0, content="true")
  inspect(first == second, content="true")
  inspect("\{mod}" == before, content="true")
  inspect(mod.getTargetTriple() == triple, content="true")
  inspect(mod.getDataLayoutStr() == layout, content="true")
}

///|
fn build_roundtrip_bitcode_module() -> (@IR.Context, @IR.Module) raise {
  let ctx = @IR.Context::new()
  let mod = ctx.addModule("bitcode_roundtrip")
  let i32_ty = ctx.getInt32Ty()
  let gv = mod.addGlobalVariable(
    i32_ty,
    "counter",
    initializer=ctx.getConstInt32(7),
  )
  gv.setLinkage(@IR.InternalLinkage)
  let gc = mod.addGlobalConstant(i32_ty, "magic", ctx.getConstInt32(42))
  gc.setVisibility(@IR.HiddenVisibility)
  let ext_decl = mod.addGlobalVariable(i32_ty, "ext_var")
  ignore(ext_decl)
  let fty = ctx.getFunctionType(i32_ty, [i32_ty])
  let func = mod.addFunction(fty, "add_magic")
  guard func.getArg(0) is Some(arg) else { fail("missing arg 0") }
  let entry = func.addBasicBlock(name="entry")
  let builder = ctx.createBuilder()
  builder.setInsertPoint(entry)
  let loaded = builder.createLoad(i32_ty, gc, name="m")
  let sum = builder.createAdd(arg, loaded, name="sum")
  builder.createRet(sum) |> ignore
  mod.addModuleFlagInt(
    @IR.Warning,
    "Debug Info Version",
    @IR.debugMetadataVersion(),
  )
  mod.verify()
  (ctx, mod)
}

///|
test "writeBitCodeToBytes and parseBitcodeFromBytes round-trip across contexts" {
  let (_, orig) = build_roundtrip_bitcode_module()
  let bitcode = orig.writeBitCodeToBytes()
  let fresh_ctx = @IR.Context::new()
  let parsed = fresh_ctx.parseBitcodeFromBytes(bitcode)
  parsed.verify()
  guard parsed.getFunction("add_magic") is Some(func) else {
    fail("missing add_magic after parseBitcodeFromBytes")
  }
  inspect(func.isDeclaration(), content="false")
  inspect(parsed.getGlobals().length(), content="3")
  guard parsed.getGlobal("counter") is Some(counter) else {
    fail("missing counter global")
  }
  assert_true(counter.asGlobalEnum() is @IR.GlobalVariable(_))
  assert_false(counter.isDeclaration())
  assert_true(counter.getLinkage() is @IR.InternalLinkage)
  guard parsed.getGlobal("magic") is Some(magic) else {
    fail("missing magic global")
  }
  assert_true(magic.asGlobalEnum() is @IR.GlobalConstant(_))
  assert_false(magic.isDeclaration())
  assert_eq(magic.getVisibility(), @IR.HiddenVisibility)
  guard parsed.getGlobal("ext_var") is Some(ext_var) else {
    fail("missing ext_var global")
  }
  assert_true(ext_var.asGlobalEnum() is @IR.GlobalVariable(_))
  assert_true(ext_var.isDeclaration())
  assert_eq(parsed.getDebugMetadataVersion(), @IR.debugMetadataVersion())
}

///|
test "writeBitCodeToFile and parseBitcodeFromFile round-trip across contexts" {
  let (_, orig) = build_roundtrip_bitcode_module()
  let bc_path = "/tmp/llvm-mbt-bitcode-roundtrip-test.bc"
  orig.writeBitCodeToFile(bc_path)
  let fresh_ctx = @IR.Context::new()
  let parsed = fresh_ctx.parseBitcodeFromFile(bc_path)
  parsed.verify()
  guard parsed.getFunction("add_magic") is Some(func) else {
    fail("missing add_magic after parseBitcodeFromFile")
  }
  inspect(func.isDeclaration(), content="false")
  inspect(parsed.getGlobals().length(), content="3")
  assert_eq(parsed.getDebugMetadataVersion(), @IR.debugMetadataVersion())
}

///|
test "parseBitcodeFromBytes rejects empty and corrupt streams with diagnostics" {
  let ctx = @IR.Context::new()
  let invalid_inputs : Array[Bytes] = [
    b"", b"not valid llvm bitcode", b"BC\xc0\xde\x00\x01",
  ]
  for bytes in invalid_inputs {
    try ctx.parseBitcodeFromBytes(bytes) catch {
      @IR.BitcodeError::ParseFailed(message) => assert_false(message.is_empty())
      @IR.BitcodeError::ReadFailed(message) =>
        fail("unexpected ReadFailed for in-memory bytes: \{message}")
    } noraise {
      _ => fail("expected BitcodeError::ParseFailed")
    }
  }
  // Context remains healthy for subsequent valid bitcode parsing.
  let (_, valid) = build_roundtrip_bitcode_module()
  let reparsed = ctx.parseBitcodeFromBytes(valid.writeBitCodeToBytes())
  reparsed.verify()
}

///|
test "parseBitcodeFromFile reports NUL paths, missing files, and corrupt files" {
  let ctx = @IR.Context::new()
  try ctx.parseBitcodeFromFile("bad\u0000path.bc") catch {
    @IR.StringError::ContainsNul => ()
    _ => fail("expected StringError::ContainsNul")
  } noraise {
    _ => fail("expected ContainsNul error")
  }
  try ctx.parseBitcodeFromFile("/dev/null/llvm-mbt-missing.bc") catch {
    @IR.BitcodeError::ReadFailed(message) => assert_false(message.is_empty())
    _ => fail("expected BitcodeError::ReadFailed")
  } noraise {
    _ => fail("expected ReadFailed error")
  }
  // Emit a real non-bitcode file (native object) and verify ParseFailed.
  let non_bc_path = "/tmp/llvm-mbt-not-bitcode-test.o"
  let mod = ctx.addModule("non_bitcode")
  let tm = @IR.TargetMachine::host(@IR.TargetMachineOptions::default())
  tm.configureModule(mod)
  mod.verify()
  tm.emitObjectToFile(mod, non_bc_path)
  try ctx.parseBitcodeFromFile(non_bc_path) catch {
    @IR.BitcodeError::ParseFailed(message) => assert_false(message.is_empty())
    _ => fail("expected BitcodeError::ParseFailed for object file")
  } noraise {
    _ => fail("expected ParseFailed error")
  }
}
