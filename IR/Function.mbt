///|
/// Module-owned LLVM function declaration or definition.
///
/// A function begins as a declaration and becomes a definition as basic blocks
/// are added. Its signature is context-owned; arguments and blocks are anchored
/// to the same module as the function.
///
/// **Lifecycle:** The wrapper retains its owning module. Removal or deletion of
/// the function through the raw layer can still invalidate this and derived
/// wrappers.
pub struct Function {
  priv value : ModuleAnchoredValue
}

///|
fn Function::from_raw(value_ref : ValueRef, owner_module : Module) -> Function {
  Function::{ value: ModuleAnchoredValue::new(value_ref, owner_module), }
}

///|
fn Function::get_module(self : Function) -> Module {
  self.value.get_module()
}

///|
/// Returns the internal borrowed LLVM value handle.
fn Function::get_raw_value_ref(self : Function) -> ValueRef {
  self.value.get_raw_ref()
}

///|
/// Classifies this wrapper as `ValueEnum::Function`.
pub impl Value for Function with fn asValueEnum(self) {
  Function(self)
}

///|
/// Classifies this function's address as `ConstantEnum::Function`.
///
/// The inherited `Value::getType` reports the address's pointer type;
/// `Function::getType` continues to report the function signature.
///
/// **Lifecycle:** The constant view retains the function's owning module.
/// Aggregates containing this address retain the same module and may only be
/// installed in that module. Raw deletion of the function invalidates its views.
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("callable")
///   let entry = mod.addFunction(ctx.getFunctionType(ctx.getVoidTy(), []), "entry")
///   let descriptor = ctx.getConstStruct([
///     entry,
///     ctx.getConstPointerNull(ctx.getPtrTy()),
///   ])
///   mod.addGlobalConstant(descriptor.getType(), "descriptor", descriptor)
///   |> ignore
///   mod.verify()
/// }
/// ```
pub impl Constant for Function with fn asConstantEnum(self) {
  Function(self)
}

///|
/// Classifies this wrapper as `GlobalEnum::Function`.
pub impl GlobalValue for Function with fn asGlobalEnum(self) {
  Function(self)
}

///|
fn Function::getNextFunction(self : Self) -> Function? {
  let valueref = @raw.llvm_get_next_function(self.get_raw_value_ref())
  unless(@raw.llvm_value_ref_is_null(valueref), () => {
    Function::from_raw(valueref, self.get_module())
  })
}

//fn Function::getPreviousFunction(self: Self) -> Function? {
//  let valueref = @raw.llvm_get_previous_function(self.get_raw_value_ref())
//  @option.unless(
//    @raw.llvm_value_ref_is_null(valueref),
//    () => Function(valueref)
//  )
//}

///|
/// Returns the optional function name.
///
/// **Errors:** Raises `StringError::MalformedUtf8` if LLVM returns invalid
/// UTF-8.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "plus1")
///   assert_eq(fval.getName(), Some("plus1"))
/// }
/// ```
pub fn Function::getName(self : Self) -> String? raise StringError {
  self.getValueName()
}

///|
/// Sets the function name.
///
/// **Errors:** Raises `StringError::ContainsNul` for an embedded NUL byte.
///
/// **Side Effects:** Changes symbol lookup and the name printed in LLVM IR.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "plus1")
///   assert_eq(fval.getName(), Some("plus1"))
///
///   fval.setName("increment")
///   assert_eq(fval.getName(), Some("increment"))
/// }
/// ```
pub fn Function::setName(self : Self, name : String) -> Unit raise StringError {
  self.setValueName(name)
}

///|
/// Returns this function's signature type.
///
/// **Lifecycle:** The returned type is owned by the module's context.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "plus1")
///   inspect(fval.getType(), content="i32 (i32)")
/// }
/// ```
pub fn Function::getType(self : Self) -> FunctionType {
  let typeref = @raw.llvm_global_get_value_type(self.get_raw_value_ref())
  FunctionType::from_raw(typeref, self.get_module().getContext())
}

///|
/// Returns the number of fixed function arguments.
///
/// Variadic arguments at call sites are not part of a function definition's
/// argument list.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///
///   let f32_ty = ctx.getFloatTy()
///   let fmul_ty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///   let fma_ty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty, f32_ty])
///
///   let fmul = mod.addFunction(fmul_ty, "fmul")
///   let fma = mod.addFunction(fma_ty, "fma")
///
///   assert_eq(fmul.getNumArgs(), 2)
///   assert_eq(fma.getNumArgs(), 3)
/// }
/// ```
pub fn Function::getNumArgs(self : Self) -> Int32 {
  @raw.llvm_count_params(self.get_raw_value_ref()).reinterpret_as_int()
}

///|
/// Returns a fixed argument by zero-based index.
///
/// **Returns:** `None` for a negative or out-of-range index.
///
/// **Lifecycle:** A returned argument retains this function's module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///
///   let f32_ty = ctx.getFloatTy()
///   let fmul_ty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
///   let fmul = mod.addFunction(fmul_ty, "fmul")
///
///   inspect(fmul.getArg(0).unwrap(), content="float %0")
///   inspect(fmul.getArg(1).unwrap(), content="float %1")
///   assert_true(fmul.getArg(2) is None)
/// }
/// ```
pub fn Function::getArg(self : Self, idx : Int32) -> Argument? {
  when(idx >= 0 && idx < self.getNumArgs(), () => {
    let valueref = @raw.llvm_get_param(
      self.get_raw_value_ref(),
      idx.reinterpret_as_uint(),
    )
    Argument::construct(valueref, idx, self.get_module())
  })
}

///|
/// Returns all fixed arguments in signature order.
///
/// **Lifecycle:** Each returned argument retains this function's module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///
///   let f32_ty = ctx.getFloatTy()
///   let fmul_ty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
///   let fmul = mod.addFunction(fmul_ty, "fmul")
///
///   let args = fmul.getArgs()
///
///   inspect(args[0], content="float %0")
///   inspect(args[1], content="float %1")
/// }
/// ```
pub fn Function::getArgs(self : Self) -> Array[Argument] {
  @raw.llvm_get_params(self.get_raw_value_ref()).mapi((r, i) => {
    Argument::construct(i, r, self.get_module())
  })
}

///|
/// Adds a basic block to this function.
///
/// **Parameters:**
///
/// - `name`: Optional block name.
/// - `before`: When present, inserts immediately before that block; otherwise
///   appends to the function.
///
/// Both forms create the block in this function's Context, including its native
/// label type and any control-flow instructions derived from the block.
///
/// **Preconditions:** `before` must belong to this function and module. The
/// implementation does not validate this relationship before calling LLVM.
///
/// **Errors:** Raises `StringError::ContainsNul` if `name` contains an embedded
/// NUL byte.
///
/// **Side Effects:** Mutates the function's block list.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///
///   let void_ty = ctx.getVoidTy()
///   let fty = ctx.getFunctionType(void_ty, [])
///
///   let fval = mod.addFunction(fty, "foo")
///
///   let _ = fval.addBasicBlock(name="entry")
///   let _ = fval.addBasicBlock()
///   let _ = fval.addBasicBlock()
///
///   assert_eq(fval.getNumBasicBlocks(), 3)
/// }
/// ```
pub fn Function::addBasicBlock(
  self : Self,
  name~ : String = "",
  before~ : BasicBlock? = None,
) -> BasicBlock raise StringError {
  let context = self.getContext().get_raw_ref()
  let blockref = match before {
    None =>
      @raw.llvm_append_basic_block_in_context(
        context,
        self.get_raw_value_ref(),
        name,
      ) catch {
        @raw.EmbeddedNul => raise ContainsNul
      }
    Some(bb) =>
      @raw.llvm_insert_basic_block_in_context(context, bb.get_raw_ref(), name) catch {
        @raw.EmbeddedNul => raise ContainsNul
      }
  }
  BasicBlock::from_raw(blockref, self.get_module())
}

///|
/// Returns the number of basic blocks currently attached to the function.
///
/// ```moonbit skip for duplicate test.
/// let ctx = Context::new()
/// let mod = ctx.addModule("demo")
///
/// let void_ty = ctx.getVoidTy()
/// let fty = ctx.getFunctionType(void_ty, [])
///
/// let fval = mod.addFunction(fty, "foo")
///
/// let entry = fval.addBasicBlock(name="entry")
/// let block1 = fval.addBasicBlock()
/// let block2 = fval.addBasicBlock()
///
/// assert_eq(fval.getNumBasicBlocks(), 3)
/// ```
pub fn Function::getNumBasicBlocks(self : Self) -> Int32 {
  @raw.llvm_count_basic_blocks(self.get_raw_value_ref()).reinterpret_as_int()
}

///|
/// Returns all currently attached basic blocks in function order.
///
/// **Lifecycle:** Each returned block retains this function's module.
///
/// ```moonbit skip for duplicate test.
/// let ctx = Context::new()
/// let mod = ctx.addModule("demo")
///
/// let void_ty = ctx.getVoidTy()
/// let fty = ctx.getFunctionType(void_ty, [])
///
/// let fval = mod.addFunction(fty, "foo")
///
/// let _ = fval.addBasicBlock(name="entry")
/// let _ = fval.addBasicBlock()
/// let _ = fval.addBasicBlock()
///
/// assert_eq(fval.getBasicBlocks().length(), 3)
/// ```
pub fn Function::getBasicBlocks(self : Self) -> Array[BasicBlock] {
  @raw.llvm_get_basic_blocks(self.get_raw_value_ref()).map(r => {
    BasicBlock::from_raw(r, self.get_module())
  })
}

///|
/// Adds or replaces a supported function attribute.
///
/// **Preconditions:** The attribute must be valid for this signature and target
/// ABI; complete validation is deferred to LLVM's verifier.
///
/// **Side Effects:** Mutates function attributes and may affect optimization or
/// code generation.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createAdd(arg1, arg2, name="sum")
///   let _ = builder.createRet(add)
///
///   fval.addFnAttr(NoInline)
///
///   let expect =
///     #|; Function Attrs: noinline
///     #|define i32 @add_demo(i32 %0, i32 %1) #0 {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
/// }
/// ```
pub fn Function::addFnAttr(self : Self, attr : FnAttr) -> Unit {
  let fn_attr = attr.to_llvm_attr(self.getContext())
  @raw.llvm_add_attribute_at_index(
    self.get_raw_value_ref(),
    @uint.MAX_VALUE,
    fn_attr.0,
  )
}

///|
/// Removes the selected function-attribute kind if present.
///
/// **Side Effects:** Mutates function attributes.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createAdd(arg1, arg2, name="sum")
///   let _ = builder.createRet(add)
///
///   fval.addFnAttr(NoInline)
///
///   let expect =
///     #|; Function Attrs: noinline
///     #|define i32 @add_demo(i32 %0, i32 %1) #0 {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
///
///   fval.removeFnAttr(NoInline)
///   let expect =
///     #|define i32 @add_demo(i32 %0, i32 %1) {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
/// }
/// ```
pub fn Function::removeFnAttr(self : Self, fn_attr : FnAttr) -> Unit {
  let kind_n = @raw.llvm_get_enum_attribute_kind_for_name(fn_attr.attr_name())
  @raw.llvm_remove_enum_attribute_at_index(
    self.get_raw_value_ref(),
    @uint.MAX_VALUE,
    kind_n,
  )
}

///|
/// Returns the number of function-level attributes currently attached.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createAdd(arg1, arg2, name="sum")
///   let _ = builder.createRet(add)
///
///   fval.addFnAttr(NoInline)
///   assert_eq(fval.countFnAttrs(), 1)
///
///   fval.addFnAttr(AlwaysInline)
///   assert_eq(fval.countFnAttrs(), 2)
///
///   fval.removeFnAttr(NoInline)
///   assert_eq(fval.countFnAttrs(), 1)
/// }
/// ```
pub fn Function::countFnAttrs(self : Self) -> Int32 {
  @raw.llvm_get_attribute_count_at_index(
    self.get_raw_value_ref(),
    @uint.MAX_VALUE,
  ).reinterpret_as_int()
}

///|
/// Adds or replaces a supported parameter attribute on parameter `index`.
///
/// **Parameters:**
///
/// - `index`: Zero-based fixed parameter index.
/// - `attr`: Parameter attribute to attach.
///
/// **Errors:** Raises `IndexOutOfBounds` when `index` is negative or outside
/// `0..<self.getNumArgs()`.
///
/// **Preconditions:** The attribute must be valid for the parameter's type and
/// target ABI; complete validation is deferred to LLVM's verifier. For
/// `StructRet(ty)`, `ty` must belong to the same `Context` as this function.
///
/// **Panics:** Aborts if `attr` is `StructRet(ty)` and `ty` belongs to a
/// different `Context`.
///
/// **Side effects:** Mutates the corresponding function parameter attributes.
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("sret_fn")
///   let large = ctx.getStructType([
///     ctx.getInt64Ty(),
///     ctx.getInt64Ty(),
///     ctx.getInt64Ty(),
///   ])
///   let fty = ctx.getFunctionType(ctx.getVoidTy(), [ctx.getPtrTy()])
///   let fn_val = mod.addFunction(fty, "make_large")
///   fn_val.addParamAttr(0, @IR.StructRet(large))
///   inspect(
///     fn_val,
///     content=(
///       #|declare void @make_large(ptr sret({ i64, i64, i64 }))
///       #|
///     ),
///   )
/// }
/// ```
pub fn Function::addParamAttr(
  self : Self,
  index : Int32,
  attr : ParamAttr,
) -> Unit raise IndexOutOfBounds {
  guard self.getArg(index) is Some(arg) else {
    raise IndexOutOfBounds("Function parameter index out of bounds: \{index}")
  }
  arg.addAttr(attr)
}

///|
/// Removes the selected parameter-attribute kind from parameter `index` if
/// present.
///
/// **Parameters:**
///
/// - `index`: Zero-based fixed parameter index.
/// - `attr`: Parameter attribute whose kind is removed; payload values are
///   ignored during removal.
///
/// **Errors:** Raises `IndexOutOfBounds` when `index` is negative or outside
/// `0..<self.getNumArgs()`.
///
/// **Side effects:** Mutates the corresponding function parameter attributes.
pub fn Function::removeParamAttr(
  self : Self,
  index : Int32,
  attr : ParamAttr,
) -> Unit raise IndexOutOfBounds {
  guard self.getArg(index) is Some(arg) else {
    raise IndexOutOfBounds("Function parameter index out of bounds: \{index}")
  }
  arg.removeAttr(attr)
}

///|
/// Adds or replaces a supported return-value attribute.
///
/// **Preconditions:** The attribute must be valid for the return type and target
/// ABI; complete validation is deferred to LLVM's verifier.
///
/// **Side Effects:** Mutates return attributes.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createAdd(arg1, arg2, name="sum")
///   let _ = builder.createRet(add)
///
///   fval.addRetAttr(InReg)
///
///   let expect =
///     #|define inreg i32 @add_demo(i32 %0, i32 %1) {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
/// }
/// ```
pub fn Function::addRetAttr(self : Self, attr : RetAttr) -> Unit {
  let fn_attr = attr.to_llvm_attr(self.getContext())
  @raw.llvm_add_attribute_at_index(self.get_raw_value_ref(), 0, fn_attr.0)
}

///|
/// Removes the selected return-attribute kind if present.
///
/// **Side Effects:** Mutates return attributes.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createAdd(arg1, arg2, name="sum")
///   let _ = builder.createRet(add)
///
///   fval.addRetAttr(InReg)
///
///   let expect =
///     #|define inreg i32 @add_demo(i32 %0, i32 %1) {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
///
///   fval.removeRetAttr(InReg)
///
///   let expect =
///     #|define i32 @add_demo(i32 %0, i32 %1) {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
/// }
/// ```
pub fn Function::removeRetAttr(self : Self, ret_attr : RetAttr) -> Unit {
  let kind_n = @raw.llvm_get_enum_attribute_kind_for_name(ret_attr.attr_name())
  @raw.llvm_remove_enum_attribute_at_index(self.get_raw_value_ref(), 0, kind_n)
}

///|
/// Adds or replaces a string function attribute such as
/// `"frame-pointer"="all"`.
///
/// String attributes carry target and code-generator options that have no
/// enum attribute, for example `"frame-pointer"` (`"none"`, `"non-leaf"`, or
/// `"all"`) or `"target-cpu"`.
///
/// **Parameters:**
///
/// - `kind`: The attribute key.
/// - `value`: The attribute value; an empty value prints as `"kind"`.
///
/// **Side effects:** Mutates function attributes.
///
/// **LLVM API:** `LLVMCreateStringAttribute` and `LLVMAddAttributeAtIndex`.
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("attrs")
///   let f = mod.addFunction(ctx.getFunctionType(ctx.getVoidTy(), []), "f")
///   f.addFnStringAttr("frame-pointer", value="all")
///   f.addFnAttr(UWTable(Async))
///   debug_inspect(f.getFnStringAttr("frame-pointer"), content="Some(\"all\")")
///   f.removeFnStringAttr("frame-pointer")
///   debug_inspect(f.getFnStringAttr("frame-pointer"), content="None")
/// }
/// ```
pub fn Function::addFnStringAttr(
  self : Self,
  kind : String,
  value~ : String = "",
) -> Unit {
  let attr = @raw.llvm_create_string_attribute(
    self.getContext().get_raw_ref(),
    kind,
    value,
  )
  @raw.llvm_add_attribute_at_index(
    self.get_raw_value_ref(),
    @uint.MAX_VALUE,
    attr,
  )
}

///|
/// Returns the value of the string function attribute `kind`.
///
/// **Returns:** `None` when the attribute is absent; `Some("")` for an
/// attribute without a value.
///
/// **Errors:** Raises `StringError::MalformedUtf8` if LLVM returns a value that
/// is not valid UTF-8.
pub fn Function::getFnStringAttr(
  self : Self,
  kind : String,
) -> String? raise StringError {
  let attr = @raw.llvm_get_string_attribute_at_index(
    self.get_raw_value_ref(),
    @uint.MAX_VALUE,
    kind,
  )
  string_attribute_value(attr)
}

///|
/// Removes the string function attribute `kind` if present.
///
/// **Side effects:** Mutates function attributes.
pub fn Function::removeFnStringAttr(self : Self, kind : String) -> Unit {
  @raw.llvm_remove_string_attribute_at_index(
    self.get_raw_value_ref(),
    @uint.MAX_VALUE,
    kind,
  )
}

///|
fn string_attribute_value(
  attr : @raw.LLVMAttributeRef,
) -> String? raise StringError {
  guard !attr.is_null() else { None }
  let value = @raw.llvm_get_string_attribute_value(attr) catch {
    @utf8.Malformed(bytes) => raise MalformedUtf8(bytes.to_owned())
  }
  Some(value)
}

///|
/// Attaches `subprogram` as this function's debug-information descriptor.
///
/// Instructions of a function with a subprogram may carry debug locations
/// whose scope chain ends in this subprogram.
///
/// **Errors:** Raises `MetadataContextMismatch` when `subprogram` belongs to
/// another context.
///
/// **Preconditions:** A function definition needs a definition subprogram
/// (`isDefinition=true`), and a definition subprogram may be attached to only
/// one function; the verifier rejects violations.
///
/// **Side effects:** Sets the function's `!dbg` attachment.
///
/// **LLVM API:** `LLVMSetSubprogram`.
///
/// **See also:** `DIBuilder` for a complete example.
pub fn Function::setSubprogram(
  self : Self,
  subprogram : DISubprogram,
) -> Unit raise DebugInfoError {
  check_metadata_context(self.getContext(), subprogram.value.context)
  @raw.llvm_set_subprogram(self.get_raw_value_ref(), subprogram.value.md)
}

///|
/// Returns the function's debug-information descriptor, if attached.
///
/// **LLVM API:** `LLVMGetSubprogram`.
pub fn Function::getSubprogram(self : Self) -> DISubprogram? {
  let md = @raw.llvm_get_subprogram(self.get_raw_value_ref())
  unless(md.is_null(), () => DISubprogram::from_raw(md, self.getContext()))
}

///|
/// Writes the complete LLVM function declaration or definition.
pub impl Show for Function with fn output(self, logger) {
  let s = @raw.llvm_print_value_to_string(self.get_raw_value_ref()) catch {
    error => "<LLVM function text unavailable: \{error}>"
  }
  logger.write_string(s)
}

// ==================================================
// Argument
// ==================================================

///|
/// Module-anchored view of one fixed function argument.
///
/// The wrapper records the argument's zero-based index for attribute APIs.
///
/// **Lifecycle:** It retains the function's module. If the function is erased
/// through the raw layer, this wrapper becomes invalid.
pub struct Argument {
  priv value_ref : ValueRef
  priv idx : Int32
  priv owner_module : Module
}

///|
fn Argument::construct(
  value_ref : ValueRef,
  idx : Int32,
  owner_module : Module,
) -> Self {
  Argument::{ value_ref, idx, owner_module, }
}

///|
fn Argument::inner(self : Self) -> ValueRef {
  self.value_ref
}

///|
fn Argument::get_module(self : Argument) -> Module {
  self.owner_module
}

///|
/// Returns the internal borrowed LLVM value handle.
fn Argument::get_raw_value_ref(self : Argument) -> ValueRef {
  self.inner()
}

///|
/// Classifies this wrapper as `ValueEnum::Argument`.
pub impl Value for Argument with fn asValueEnum(self) {
  Argument(self)
}

///|
/// Returns the optional argument name.
///
/// **Errors:** Raises `StringError::MalformedUtf8` if LLVM returns invalid
/// UTF-8.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///
///   let f32_ty = ctx.getFloatTy()
///   let fmul_ty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
///   let fmul = mod.addFunction(fmul_ty, "fmul")
///
///   let arg0 = fmul.getArg(0).unwrap()
///   assert_eq(arg0.getName(), None)
///   arg0.setName("a")
///   assert_eq(arg0.getName(), Some("a"))
/// }
/// ```
pub fn Argument::getName(self : Self) -> String? raise StringError {
  self.getValueName()
}

///|
/// Sets the argument name.
///
/// **Errors:** Raises `StringError::ContainsNul` for an embedded NUL byte.
///
/// **Side Effects:** Changes the name printed in the containing function.
///
/// ```moonbit skip due to duplicate test.
/// let ctx = Context::new()
/// let mod = ctx.addModule("demo")
///
/// let f32_ty = ctx.getFloatTy()
/// let fmul_ty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
/// let fmul = mod.addFunction(fmul_ty, "fmul")
///
/// let arg0 = fmul.getArg(0).unwrap()
/// assert_eq(arg0.getName(), None)
/// arg0.setName("a")
/// assert_eq(arg0.getName(), Some("a"))
/// ```
pub fn Argument::setName(self : Self, name : String) -> Unit raise StringError {
  self.setValueName(name)
}

///|
/// Returns the function that owns this argument.
///
/// **Lifecycle:** The returned wrapper retains the same module.
pub fn Argument::getFunction(self : Self) -> Function {
  let func_ref = @raw.llvm_get_param_parent(self.get_raw_value_ref())
  Function::from_raw(func_ref, self.get_module())
}

///|
/// Adds or replaces a supported parameter attribute.
///
/// **Preconditions:** The attribute must be valid for this argument's type and
/// target ABI; complete validation is deferred to LLVM's verifier. For
/// `StructRet(ty)`, `ty` must belong to the same `Context` as this argument.
///
/// **Panics:** Aborts if `attr` is `StructRet(ty)` and `ty` belongs to a
/// different `Context`.
///
/// **Side Effects:** Mutates the corresponding function parameter attributes.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createAdd(arg1, arg2, name="sum")
///   let _ = builder.createRet(add)
///
///   arg1.addAttr(NonNull)
///   arg2.addAttr(InReg)
///
///   let expect =
///     #|define i32 @add_demo(i32 nonnull %0, i32 inreg %1) {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
/// }
/// ```
pub fn Argument::addAttr(self : Self, attr : ParamAttr) -> Unit {
  let param_attr = attr.to_llvm_attr(self.getContext())
  @raw.llvm_add_attribute_at_index(
    self.getFunction().get_raw_value_ref(),
    self.idx.reinterpret_as_uint() + 1,
    param_attr.0,
  )
}

///|
/// Removes the selected parameter-attribute kind if present.
///
/// **Side Effects:** Mutates the corresponding function parameter attributes.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createAdd(arg1, arg2, name="sum")
///   let _ = builder.createRet(add)
///
///   arg1.addAttr(NonNull)
///   arg1.addAttr(InReg)
///   arg2.addAttr(InReg)
///
///   let expect =
///     #|define i32 @add_demo(i32 inreg nonnull %0, i32 inreg %1) {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
///
///   arg1.removeAttr(NonNull)
///
///   let expect =
///     #|define i32 @add_demo(i32 inreg %0, i32 inreg %1) {
///     #|entry:
///     #|  %sum = add i32 %0, %1
///     #|  ret i32 %sum
///     #|}
///     #|
///
///   inspect(fval, content=expect)
/// }
/// ```
pub fn Argument::removeAttr(self : Self, attr : ParamAttr) -> Unit {
  let kind_n = @raw.llvm_get_enum_attribute_kind_for_name(attr.attr_name())
  @raw.llvm_remove_enum_attribute_at_index(
    self.getFunction().get_raw_value_ref(),
    self.idx.reinterpret_as_uint() + 1,
    kind_n,
  )
}

///|
/// Writes this typed argument using LLVM syntax.
pub impl Show for Argument with fn output(self, logger) {
  let s = @raw.llvm_print_value_to_string(self.get_raw_value_ref()) catch {
    error => "<LLVM argument text unavailable: \{error}>"
  }
  logger.write_string(s)
}
