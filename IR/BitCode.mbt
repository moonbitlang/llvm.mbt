///|
/// Reports a failure while reading or parsing LLVM bitcode.
pub suberror BitcodeError {
  /// LLVM could not open or read the requested bitcode file; contains LLVM's
  /// diagnostic.
  ReadFailed(String)
  /// LLVM rejected the bitcode stream as malformed or unsupported; contains
  /// LLVM's diagnostic.
  ParseFailed(String)
}

///|
/// Reports a failure while linking LLVM modules.
pub suberror LinkError {
  /// The source module belongs to a different `Context` than the destination
  /// module.
  LinkContextMismatch
  /// LLVM's module linker rejected the merge; contains LLVM's diagnostic.
  LinkFailed(String)
}

///|
/// Reads an LLVM bitcode file at `filename` and parses it into a new `Module`
/// owned by this `Context`.
///
/// The temporary LLVM memory buffer is disposed before returning, so the
/// returned module has no dependency on the filesystem afterward.
///
/// **Parameters:**
///
/// - `filename`: Path to an LLVM bitcode file (must not contain an embedded
///   NUL byte).
///
/// **Returns:** A newly parsed `Module` owned by and retaining this `Context`.
///
/// **Errors:**
///
/// - `StringError::ContainsNul` when `filename` contains an embedded NUL byte.
/// - `BitcodeError::ReadFailed` when LLVM cannot open or read `filename`,
///   carrying LLVM's diagnostic.
/// - `BitcodeError::ParseFailed` when the file contents are not valid bitcode,
///   carrying LLVM's diagnostic.
///
/// **Lifecycle:** The returned `Module` retains this `Context` and disposes its
/// native `LLVMModuleRef` automatically when unreachable.
///
/// **Thread safety:** Do not concurrently mutate this `Context` or its modules
/// while parsing.
///
/// **LLVM API:** `LLVMCreateMemoryBufferWithContentsOfFile` and
/// `LLVMParseBitcodeInContext2` with scoped context diagnostic capture.
///
/// **See also:**
///
/// - `Context::parseBitcodeFromBytes`
/// - `Module::writeBitCodeToFile`
/// - `Module::linkBitcodeFromFile`
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let outcome = try ctx.parseBitcodeFromFile("/dev/null/missing.bc") catch {
///     @IR.BitcodeError::ReadFailed(msg) => !msg.is_empty()
///     _ => false
///   } noraise {
///     _ => false
///   }
///   inspect(outcome, content="true")
/// }
/// ```
pub fn Context::parseBitcodeFromFile(
  self : Self,
  filename : String,
) -> Module raise {
  let (raw_mod, message, status) = @raw.llvm_parse_bitcode_from_file(
    self.get_raw_ref(),
    filename,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match status {
    0 => {
      guard !raw_mod.is_null() else { raise ParseFailed(message) }
      Module::from_raw(raw_mod, self)
    }
    1 => raise ReadFailed(message)
    _ => raise ParseFailed(message)
  }
}

///|
/// Parses an in-memory LLVM bitcode byte buffer into a new `Module` owned by
/// this `Context`.
///
/// LLVM copies the input bytes into a transient memory buffer and disposes it
/// before returning, so the returned module does not borrow `bitcode`.
///
/// **Parameters:**
///
/// - `bitcode`: Complete binary LLVM bitcode stream, such as bytes produced by
///   `Module::writeBitCodeToBytes`.
///
/// **Returns:** A newly parsed `Module` owned by and retaining this `Context`.
///
/// **Errors:**
///
/// - `BitcodeError::ParseFailed` when `bitcode` is empty, truncated, or not a
///   valid LLVM bitcode stream, carrying LLVM's diagnostic.
///
/// **Lifecycle:** The returned `Module` retains this `Context` and disposes its
/// native `LLVMModuleRef` automatically when unreachable.
///
/// **Thread safety:** Do not concurrently mutate this `Context` or its modules
/// while parsing.
///
/// **LLVM API:** `LLVMCreateMemoryBufferWithMemoryRangeCopy` and
/// `LLVMParseBitcodeInContext2` with scoped context diagnostic capture.
///
/// **See also:**
///
/// - `Context::parseBitcodeFromFile`
/// - `Module::writeBitCodeToBytes`
/// - `Module::linkBitcodeFromBytes`
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let src = ctx.addModule("producer")
///   let fty = ctx.getFunctionType(ctx.getInt32Ty(), [])
///   let f = src.addFunction(fty, "answer")
///   let bb = f.addBasicBlock(name="entry")
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(bb)
///   builder.createRet(ctx.getConstInt32(42)) |> ignore
///   let bytes = src.writeBitCodeToBytes()
///   let ctx2 = @IR.Context::new()
///   let parsed = ctx2.parseBitcodeFromBytes(bytes)
///   parsed.verify()
///   inspect(parsed.getFunction("answer") is Some(_), content="true")
/// }
/// ```
pub fn Context::parseBitcodeFromBytes(
  self : Self,
  bitcode : Bytes,
) -> Module raise BitcodeError {
  let (raw_mod, message, failed) = @raw.llvm_parse_bitcode_from_bytes(
    self.get_raw_ref(),
    bitcode,
  )
  guard !failed && !raw_mod.is_null() else { raise ParseFailed(message) }
  Module::from_raw(raw_mod, self)
}

///|
/// Reads an LLVM bitcode file at `filename`, parses it in this module's
/// `Context`, and links it directly into this module without cloning.
///
/// This is the fast file-backed linking path for multi-module compilation and
/// LTO: the parsed bitcode is materialized transiently and consumed directly by
/// `LLVMLinkModules2`.
///
/// **Parameters:**
///
/// - `filename`: Path to an LLVM bitcode file (must not contain an embedded
///   NUL byte).
///
/// **Errors:**
///
/// - `StringError::ContainsNul` when `filename` contains an embedded NUL byte.
/// - `BitcodeError::ReadFailed` when LLVM cannot open or read `filename`,
///   carrying LLVM's diagnostic.
/// - `BitcodeError::ParseFailed` when the file contents are not valid bitcode,
///   carrying LLVM's diagnostic.
/// - `LinkError::LinkFailed` when LLVM's linker rejects the merge (for example,
///   duplicate strong definitions or incompatible module flags), carrying
///   LLVM's diagnostic.
///
/// **Lifecycle:** Existing wrappers pointing to declarations in `self` may be
/// updated or replaced during linking; query functions and globals from `self`
/// after linking when fresh handles are needed.
///
/// **Side effects:** Mutates `self` in place. On `LinkError::LinkFailed`, LLVM
/// may have already partially merged IR into `self` before reporting failure.
///
/// **Thread safety:** Do not concurrently mutate `self` or other modules in its
/// `Context` while linking.
///
/// **LLVM API:** `LLVMCreateMemoryBufferWithContentsOfFile`,
/// `LLVMParseBitcodeInContext2`, and `LLVMLinkModules2` with scoped diagnostic
/// capture.
///
/// **See also:**
///
/// - `Module::linkBitcodeFromBytes`
/// - `Module::linkFrom`
/// - `Context::parseBitcodeFromFile`
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let dest = ctx.addModule("dest")
///   let outcome = try dest.linkBitcodeFromFile("/dev/null/missing.bc") catch {
///     @IR.BitcodeError::ReadFailed(msg) => !msg.is_empty()
///     _ => false
///   } noraise {
///     _ => false
///   }
///   inspect(outcome, content="true")
/// }
/// ```
pub fn Module::linkBitcodeFromFile(
  self : Self,
  filename : String,
) -> Unit raise {
  let (message, status) = @raw.llvm_link_bitcode_from_file(
    self.get_raw_ref(),
    filename,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match status {
    0 => ()
    1 => raise ReadFailed(message)
    2 => raise ParseFailed(message)
    _ => raise LinkFailed(message)
  }
}

///|
/// Parses an in-memory LLVM bitcode stream in this module's `Context` and links
/// it directly into this module without cloning.
///
/// This is the fast in-memory linking path: the parsed bitcode is materialized
/// transiently and consumed directly by `LLVMLinkModules2`, avoiding an extra
/// `LLVMCloneModule`.
///
/// **Parameters:**
///
/// - `bitcode`: Complete binary LLVM bitcode stream, such as bytes produced by
///   `Module::writeBitCodeToBytes`.
///
/// **Errors:**
///
/// - `BitcodeError::ParseFailed` when `bitcode` is empty, truncated, or not a
///   valid LLVM bitcode stream, carrying LLVM's diagnostic.
/// - `LinkError::LinkFailed` when LLVM's linker rejects the merge (for example,
///   duplicate strong definitions or incompatible module flags), carrying
///   LLVM's diagnostic.
///
/// **Lifecycle:** The input `bitcode` bytes are not retained after this call.
/// Existing wrappers pointing to declarations in `self` may be updated or
/// replaced during linking.
///
/// **Side effects:** Mutates `self` in place. On `LinkError::LinkFailed`, LLVM
/// may have already partially merged IR into `self` before reporting failure.
///
/// **Thread safety:** Do not concurrently mutate `self` or other modules in its
/// `Context` while linking.
///
/// **LLVM API:** `LLVMCreateMemoryBufferWithMemoryRangeCopy`,
/// `LLVMParseBitcodeInContext2`, and `LLVMLinkModules2` with scoped diagnostic
/// capture.
///
/// **See also:**
///
/// - `Module::linkBitcodeFromFile`
/// - `Module::linkFrom`
/// - `Context::parseBitcodeFromBytes`
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let helper_mod = ctx.addModule("helper")
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [])
///   let f = helper_mod.addFunction(fty, "seven")
///   let bb = f.addBasicBlock(name="entry")
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(bb)
///   builder.createRet(ctx.getConstInt32(7)) |> ignore
///   let bitcode = helper_mod.writeBitCodeToBytes()
///   let dest = ctx.addModule("dest")
///   dest.linkBitcodeFromBytes(bitcode)
///   dest.verify()
///   guard dest.getFunction("seven") is Some(linked) else {
///     fail("expected linked function")
///   }
///   inspect(linked.isDeclaration(), content="false")
/// }
/// ```
pub fn Module::linkBitcodeFromBytes(self : Self, bitcode : Bytes) -> Unit raise {
  let (message, status) = @raw.llvm_link_bitcode_from_bytes(
    self.get_raw_ref(),
    bitcode,
  )
  match status {
    0 => ()
    2 => raise ParseFailed(message)
    _ => raise LinkFailed(message)
  }
}

///|
/// Links `src` into this module while preserving `src` intact.
///
/// Internally clones `src` before passing only the transient clone to
/// `LLVMLinkModules2`, so `src` and every `Function`, `GlobalVariable`, or
/// `GlobalConstant` wrapper derived from `src` remain completely valid on both
/// success and failure. When linking serialized bitcode, prefer
/// `Module::linkBitcodeFromBytes` or `Module::linkBitcodeFromFile` to avoid
/// cloning.
///
/// **Parameters:**
///
/// - `src`: Source module belonging to the same `Context` as `self`.
///
/// **Errors:**
///
/// - `LinkError::LinkContextMismatch` when `src` belongs to a different
///   `Context` than `self`; neither module is mutated.
/// - `LinkError::LinkFailed` when LLVM's linker rejects the merge (for example,
///   duplicate strong definitions or incompatible module flags), carrying
///   LLVM's diagnostic.
///
/// **Preconditions:** `src` and `self` must belong to the same `Context`.
///
/// **Lifecycle:** `src` and all wrappers retaining `src` remain valid and
/// unmodified after this call. Existing wrappers pointing to declarations in
/// `self` may be updated or replaced during linking.
///
/// **Side effects:** Mutates `self` in place. On `LinkError::LinkFailed`, LLVM
/// may have already partially merged IR into `self` before reporting failure.
///
/// **Thread safety:** Do not concurrently mutate `self`, `src`, or other
/// modules sharing their `Context` while linking.
///
/// **LLVM API:** `LLVMCloneModule` and `LLVMLinkModules2` with scoped
/// diagnostic capture.
///
/// **See also:**
///
/// - `Module::linkBitcodeFromBytes`
/// - `Module::linkBitcodeFromFile`
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let src = ctx.addModule("src")
///   let fty = ctx.getFunctionType(ctx.getInt32Ty(), [])
///   let f = src.addFunction(fty, "callee")
///   let bb = f.addBasicBlock(name="entry")
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(bb)
///   builder.createRet(ctx.getConstInt32(9)) |> ignore
///   let dest = ctx.addModule("dest")
///   dest.linkFrom(src)
///   dest.verify()
///   src.verify()
///   inspect(dest.getFunction("callee") is Some(_), content="true")
///   inspect(src.getFunction("callee") is Some(_), content="true")
/// }
/// ```
pub fn Module::linkFrom(self : Self, src : Module) -> Unit raise LinkError {
  guard self.getContext() == src.getContext() else { raise LinkContextMismatch }
  let (message, failed) = @raw.llvm_link_module_clone(
    self.get_raw_ref(),
    src.get_raw_ref(),
  )
  guard !failed else { raise LinkFailed(message) }
}
