///|
/// Assembly syntax dialect selected for an inline-assembly snippet.
///
/// Dialect support is target-dependent; these values primarily distinguish x86
/// AT&T and Intel spellings. `InlineAsm::get` defaults to `ATT`, matching LLVM.
#derive(Eq, Debug)
pub(all) enum InlineAsmDialect {
  /// AT&T-style operand order and syntax.
  ATT
  /// Intel-style operand order and syntax.
  Intel
}

///|
fn InlineAsmDialect::to_llvm(
  self : InlineAsmDialect,
) -> @raw.LLVMInlineAsmDialect {
  match self {
    ATT => LLVMInlineAsmDialectATT
    Intel => LLVMInlineAsmDialectIntel
  }
}

///|
fn InlineAsmDialect::from_llvm(
  dialect : @raw.LLVMInlineAsmDialect,
) -> InlineAsmDialect {
  match dialect {
    LLVMInlineAsmDialectATT => ATT
    LLVMInlineAsmDialectIntel => Intel
  }
}

///|
/// Context-owned uniqued LLVM inline-assembly callee value.
///
/// An `InlineAsm` represents an inline assembly template and constraint string
/// paired with a `FunctionType` signature. Like LLVM's `llvm::InlineAsm`, it is
/// a `Value` whose opaque pointer type is `ptr` (not a `Constant`), and its
/// callee signature is retrieved with `InlineAsm::getFunctionType`.
///
/// **Construction:** Use `InlineAsm::get`.
///
/// **Lifecycle:** Inline assembly values are uniqued and owned by the
/// `Context` of their `FunctionType`, not by any `Module`, so a single
/// `InlineAsm` may be called from multiple modules sharing that context. The
/// wrapper retains its context and requires no explicit disposal.
///
/// **See also:** `IRBuilder::createInlineAsmCall`, `InlineAsmDialect`.
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("black_box_demo")
///   let i64_ty = ctx.getInt64Ty()
///   let asm_ty = ctx.getFunctionType(i64_ty, [i64_ty])
///   let black_box = @IR.InlineAsm::get(asm_ty, "", "=r,0", true)
///   let f = mod.addFunction(asm_ty, "black_box_i64")
///   guard f.getArg(0) is Some(val) else { fail("missing argument") }
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(f.addBasicBlock())
///   let call = builder.createInlineAsmCall(black_box, [val])
///   builder.createRet(call) |> ignore
///   inspect(call, content="  %2 = call i64 asm sideeffect \"\", \"=r,0\"(i64 %0)")
///   mod.verify()
/// }
/// ```
pub struct InlineAsm {
  priv value : ContextAnchoredValue
}

///|
fn InlineAsm::from_raw(value_ref : ValueRef, context : Context) -> InlineAsm {
  InlineAsm::{ value: ContextAnchoredValue::new(value_ref, context), }
}

///|
/// Returns the uniqued inline-assembly value for the given signature, template,
/// constraints, and flags.
///
/// Repeated calls with identical arguments in the same `Context` return handles
/// to the same uniqued LLVM `InlineAsm` object. Inline-assembly template and
/// constraint syntax are validated by the target backend during lowering;
/// `InlineAsm::get` does not parse or validate `asmString` or `constraints`.
///
/// **Parameters:**
///
/// - `funcType`: The signature of calls to this inline-assembly snippet. Its
///   context owns the returned `InlineAsm`.
/// - `asmString`: The assembly template string (may be empty, e.g. `""` for a
///   compiler optimization barrier).
/// - `constraints`: LLVM inline-assembly constraint string (e.g. `"=r,0"` or
///   `"r,~{memory}"`).
/// - `hasSideEffects`: Whether LLVM must treat the assembly as having
///   unmodeled side effects (`sideeffect`), preventing dead-code elimination or
///   reordering across it.
/// - `isAlignStack`: Whether the target stack must be aligned before executing
///   the snippet (`alignstack`). Defaults to `false`.
/// - `dialect`: Assembly syntax dialect (`ATT` or `Intel`). Defaults to `ATT`.
/// - `canThrow`: Whether the inline assembly may unwind (`unwind`). Defaults to
///   `false`.
///
/// **Returns:** A context-owned `InlineAsm` value usable with
/// `IRBuilder::createInlineAsmCall` or `IRBuilder::createCallPtr`.
///
/// **Preconditions:** `funcType` should be non-variadic and match the outputs
/// and inputs described by `constraints`; `InlineAsm` values may only be used
/// as call callees (not stored, returned, or passed as regular pointer values).
///
/// **Lifecycle:** Uniqued in and retained by `funcType`'s `Context`.
///
/// **LLVM API:** `LLVMGetInlineAsm` (`llvm::InlineAsm::get`).
///
/// **See also:** `IRBuilder::createInlineAsmCall`,
/// `InlineAsm::getFunctionType`.
pub fn InlineAsm::get(
  funcType : FunctionType,
  asmString : String,
  constraints : String,
  hasSideEffects : Bool,
  isAlignStack~ : Bool = false,
  dialect~ : InlineAsmDialect = ATT,
  canThrow~ : Bool = false,
) -> InlineAsm {
  let ctx = funcType.getContext()
  let value_ref = @raw.llvm_get_inline_asm(
    (funcType : &Type).get_raw_type_ref(),
    asmString,
    constraints,
    hasSideEffects,
    isAlignStack,
    dialect.to_llvm(),
    canThrow,
  )
  InlineAsm::from_raw(value_ref, ctx)
}

///|
/// Returns the `FunctionType` signature passed to `InlineAsm::get`.
///
/// Unlike `Value::getType`, which returns opaque `ptr`, this accessor returns
/// the explicit call signature required when emitting calls to the snippet.
///
/// **Lifecycle:** The returned type retains this inline assembly's context.
///
/// **LLVM API:** `LLVMGetInlineAsmFunctionType`.
pub fn InlineAsm::getFunctionType(self : Self) -> FunctionType {
  FunctionType::from_raw(
    @raw.llvm_get_inline_asm_function_type(self.get_raw_value_ref()),
    self.getContext(),
  )
}

///|
/// Returns the assembly template string stored in this inline-assembly value.
///
/// **Errors:** Raises `StringError::MalformedUtf8` if LLVM returns bytes that
/// are not valid UTF-8.
///
/// **LLVM API:** `LLVMGetInlineAsmAsmString`.
pub fn InlineAsm::getAsmString(self : Self) -> String raise StringError {
  @raw.llvm_get_inline_asm_string(self.get_raw_value_ref()) catch {
    @utf8.Malformed(bytes) => raise MalformedUtf8(bytes.to_owned())
  }
}

///|
/// Returns the raw constraint string stored in this inline-assembly value.
///
/// **Errors:** Raises `StringError::MalformedUtf8` if LLVM returns bytes that
/// are not valid UTF-8.
///
/// **LLVM API:** `LLVMGetInlineAsmConstraintString`.
pub fn InlineAsm::getConstraintString(self : Self) -> String raise StringError {
  @raw.llvm_get_inline_asm_constraint_string(self.get_raw_value_ref()) catch {
    @utf8.Malformed(bytes) => raise MalformedUtf8(bytes.to_owned())
  }
}

///|
/// Returns whether this inline-assembly value is marked `sideeffect`.
///
/// **LLVM API:** `LLVMGetInlineAsmHasSideEffects`.
pub fn InlineAsm::hasSideEffects(self : Self) -> Bool {
  @raw.llvm_get_inline_asm_has_side_effects(self.get_raw_value_ref())
}

///|
/// Returns whether this inline-assembly value is marked `alignstack`.
///
/// **LLVM API:** `LLVMGetInlineAsmNeedsAlignedStack`.
pub fn InlineAsm::isAlignStack(self : Self) -> Bool {
  @raw.llvm_get_inline_asm_needs_aligned_stack(self.get_raw_value_ref())
}

///|
/// Returns the assembly syntax dialect of this inline-assembly value.
///
/// **LLVM API:** `LLVMGetInlineAsmDialect`.
pub fn InlineAsm::getDialect(self : Self) -> InlineAsmDialect {
  InlineAsmDialect::from_llvm(
    @raw.llvm_get_inline_asm_dialect(self.get_raw_value_ref()),
  )
}

///|
/// Returns whether this inline-assembly value may unwind the stack (`unwind`).
///
/// **LLVM API:** `LLVMGetInlineAsmCanUnwind`.
pub fn InlineAsm::canThrow(self : Self) -> Bool {
  @raw.llvm_get_inline_asm_can_unwind(self.get_raw_value_ref())
}

///|
/// Returns the internal borrowed LLVM value handle.
fn InlineAsm::get_raw_value_ref(self : InlineAsm) -> ValueRef {
  self.value.get_raw_ref()
}

///|
/// Compares whether two wrappers refer to the same uniqued LLVM inline-assembly
/// value.
pub impl Eq for InlineAsm with fn equal(self, other) {
  self.get_raw_value_ref() == other.get_raw_value_ref()
}

///|
/// Classifies this wrapper as `ValueEnum::InlineAsm`.
pub impl Value for InlineAsm with fn asValueEnum(self) {
  InlineAsm(self)
}

///|
/// Returns the context that owns this inline-assembly value.
pub impl Value for InlineAsm with fn getContext(self) {
  self.value.get_context()
}

///|
/// Writes this inline-assembly value using LLVM textual IR syntax.
pub impl Show for InlineAsm with fn output(self, logger) {
  self.get_raw_value_ref().output(logger)
}
