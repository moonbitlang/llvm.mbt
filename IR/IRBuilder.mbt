// =======================================================
// IRBuilder
// =======================================================

///|
enum PositionState {
  NotSet
  Set(Module)
}

///|
/// Errors raised while constructing LLVM IR.
pub suberror BuilderError {
  /// No insertion point has been selected for an instruction-producing call.
  UnsetPosition
  /// An operand has an incompatible LLVM type; the payload contains a
  /// call-site-aware diagnostic.
  ValueTypeError(String)
  /// The selected instruction cannot serve as an insertion point, normally
  /// because it has no parent block.
  InValidInsertPoint(String)
  /// Integer or floating operands have incompatible bit widths.
  BitwidthError(String)
  /// A non-type argument violates a builder-specific constraint.
  InValidArgument(String)
}

///|
/// Represents a basic block or instruction that can position an `IRBuilder`.
///
/// **Implementor contract:** `asInsertPtEnum` must return the same live block
/// or instruction represented by the implementing value.
trait InsertPoint {
  /// Returns the concrete insertion-point classification.
  fn asInsertPtEnum(Self) -> InsertPointEnum
}

///|
/// Closed classification of supported builder insertion points.
pub enum InsertPointEnum {
  /// Positions a builder at the end of a basic block.
  BasicBlock(BasicBlock)
  /// Positions a builder immediately before an instruction.
  Instruction(&Instruction)
}

///|
/// Uses the end of this block as a builder insertion point.
pub impl InsertPoint for BasicBlock with fn asInsertPtEnum(self) {
  BasicBlock(self)
}

///|
/// Managed LLVM instruction builder created by a `Context`.
///
/// A new builder has no insertion point. After `setInsertPoint`, it retains the
/// selected block's module so returned instruction wrappers remain correctly
/// module-anchored. Repositioning replaces that module anchor.
///
/// Instruction constructors check operand/type Context and Module provenance
/// before calling LLVM, raising `ValueOwnerError` for incompatible owners.
/// Constant-folded results retain a module only when the result still contains
/// a global address. Literal scalar constants remain context-owned.
///
/// **Lifecycle:** The builder owns its native LLVM builder and retains its
/// context. It borrows insertion-point IR; erasing the selected block or
/// instruction can leave LLVM's native insertion point invalid, so reposition
/// the builder before further construction.
pub struct IRBuilder {
  priv owner : BuilderOwner
  priv mut positioned : PositionState
  priv mut at_block_end : Bool
}

///|
fn IRBuilder::get_raw_ref(self : Self) -> @raw.LLVMBuilderRef {
  self.owner.raw()
}

///|
fn IRBuilder::get_context(self : Self) -> Context {
  Context::from_owner(self.owner.context())
}

///|
fn IRBuilder::get_insert_module(self : Self) -> Module raise BuilderError {
  match self.positioned {
    Set(owner_module) => owner_module
    NotSet => raise UnsetPosition
  }
}

///|
/// Returns the block containing the current insertion point.
///
/// **Returns:** `None` before positioning or when LLVM reports no current block.
/// A returned block retains the module recorded by `setInsertPoint`.
pub fn IRBuilder::getInsertBlock(self : Self) -> BasicBlock? {
  let bb_ref = @raw.llvm_get_insert_block(self.get_raw_ref())
  match (self.positioned, @raw.llvm_bb_is_null(bb_ref)) {
    (Set(owner_module), false) =>
      Some(BasicBlock::from_raw(bb_ref, owner_module))
    _ => None
  }
}

///|
/// Positions the builder at the end of a block or immediately before an
/// instruction.
///
/// **Parameters:** `insertPt` is either a `BasicBlock` or an instruction wrapper
/// implementing the internal insertion-point contract.
///
/// **Errors:** Raises `InValidInsertPoint` when an instruction is detached.
///
/// **Side Effects:** Replaces LLVM's current insertion point and the builder's
/// retained module anchor. Later create methods insert into that module.
///
/// **Lifecycle:** Do not erase the selected block/instruction and then reuse the
/// builder without setting a new valid insertion point.
pub fn[T : InsertPoint] IRBuilder::setInsertPoint(
  self : Self,
  insertPt : T,
) -> Unit raise {
  let point = insertPt.asInsertPtEnum()
  let owner_module = match point {
    BasicBlock(bb) => {
      @raw.llvm_position_builder_at_end(self.get_raw_ref(), bb.get_raw_ref())
      bb.get_module()
    }
    Instruction(inst) => {
      let bb = match inst.getParentBasicBlock() {
        Some(bb) => bb
        None =>
          raise InValidInsertPoint(
            "Instruction as Insert Point, does not have a parent basic block",
          )
      }
      @raw.llvm_position_builder(
        self.get_raw_ref(),
        bb.get_raw_ref(),
        (inst : &Value).get_raw_value_ref(),
      )
      get_instruction_module(inst)
    }
  }
  self.owner.set_module(owner_module.get_owner())
  self.positioned = Set(owner_module)
  self.at_block_end = point is BasicBlock(_)
}

///|
/// Positions the builder immediately before `instruction`.
///
/// This overload accepts a dynamically typed instruction and is useful when an
/// instruction was obtained through APIs such as `BasicBlock::getTerminator`.
///
/// **Errors:** Raises `InValidInsertPoint` when `instruction` is detached from
/// any basic block.
///
/// **Side effects:** Replaces the builder's current insertion point and its
/// retained module anchor. Later create methods insert before `instruction`.
///
/// **Lifecycle:** Do not erase `instruction` and then reuse the builder without
/// first selecting another valid insertion point.
///
/// **See also:**
///
/// - `IRBuilder::setInsertPoint`
pub fn IRBuilder::setInsertPointBefore(
  self : Self,
  instruction : &Instruction,
) -> Unit raise BuilderError {
  guard instruction.getParentBasicBlock() is Some(bb) else {
    raise InValidInsertPoint(
      "Instruction as insert point does not have a parent basic block",
    )
  }
  @raw.llvm_position_builder(
    self.get_raw_ref(),
    bb.get_raw_ref(),
    (instruction : &Value).get_raw_value_ref(),
  )
  let owner_module = get_instruction_module(instruction)
  self.owner.set_module(owner_module.get_owner())
  self.positioned = Set(owner_module)
  self.at_block_end = false
}

///|
/// Creates a return terminator carrying `value`.
///
/// **Preconditions:** The builder must be positioned in a function whose return
/// type exactly matches `value.getType()`. Use `createRetVoid` for `void`.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `UnsetPosition` when the builder is unpositioned.
///
/// **Side Effects:** Inserts a terminator; inserting further instructions after
/// it without repositioning would produce invalid IR.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "direct_ret")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let ret = builder.createRet(arg)
///
///   inspect(ret, content="  ret i32 %0")
/// }
/// ```
pub fn IRBuilder::createRet(self : Self, value : &Value) -> ReturnInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([value])
  ReturnInst::from_raw(
    @raw.llvm_build_ret(self.get_raw_ref(), value.get_raw_value_ref()),
    self.get_insert_module(),
  )
}

///|
/// Creates a `ret void` terminator.
///
/// **Preconditions:** The containing function must return `void`.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `UnsetPosition` when the builder is unpositioned.
///
/// **Side Effects:** Inserts a terminator.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let void_ty = ctx.getVoidTy()
///   let fty = ctx.getFunctionType(void_ty, [])
///
///   let fval = mod.addFunction(fty, "direct_ret")
///   let bb = fval.addBasicBlock(name="entry")
///
///   builder.setInsertPoint(bb)
///   let ret = builder.createRetVoid()
///
///   inspect(ret, content="  ret void")
/// }
/// ```
pub fn IRBuilder::createRetVoid(self : Self) -> ReturnInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([])
  ReturnInst::from_raw(
    @raw.llvm_build_ret_void(self.get_raw_ref()),
    self.get_insert_module(),
  )
}

///|
/// Creates a stack allocation for one value of `data_ty`.
///
/// **Parameters:** `name` is the optional SSA result name.
///
/// **Preconditions:** The builder must be positioned, `data_ty` must be sized
/// and belong to the builder's context, and the insertion point must be valid in
/// a function. This API does not force entry-block placement.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `UnsetPosition` or `StringError::ContainsNul`.
///
/// **Notes:** LLVM assigns alignment from the current target data layout; this
/// method does not expose an explicit alignment parameter.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(ctx.getVoidTy(), [])
///
///   let fval = mod.addFunction(fty, "alloca_demo")
///   let bb = fval.addBasicBlock(name="entry")
///
///   builder.setInsertPoint(bb)
///   let alloca = builder.createAlloca(i32_ty, name="temp")
///
///   inspect(alloca, content="  %temp = alloca i32, align 4")
/// }
/// ```
pub fn IRBuilder::createAlloca(
  self : Self,
  data_ty : &Type,
  name~ : String = "",
) -> AllocaInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([])
  check_type_context(self.get_context(), data_ty)
  let value_ref = @raw.llvm_build_alloca(
    self.get_raw_ref(),
    data_ty.get_raw_type_ref(),
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  AllocaInst::from_raw(value_ref, self.get_insert_module())
}

///|
/// Creates a typed load from `ptr`.
///
/// **Parameters:** `load_ty` is explicit because LLVM 19 pointers are opaque.
///
/// **Preconditions:** The builder must be positioned; `ptr` must be a pointer;
/// `load_ty` must be sized, loadable, and belong to the compatible context. The
/// caller must ensure the address contains a value compatible with `load_ty`.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `UnsetPosition` or `StringError::ContainsNul`. Pointer/type
/// compatibility is currently deferred to LLVM verification.
///
/// **Notes:** Alignment is inferred by LLVM; volatility and atomic ordering are
/// not exposed by this constructor.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(ctx.getVoidTy(), [])
///
///   let fval = mod.addFunction(fty, "load_demo")
///   let bb = fval.addBasicBlock(name="entry")
///
///   builder.setInsertPoint(bb)
///   let alloca = builder.createAlloca(i32_ty, name="temp")
///   let load = builder.createLoad(i32_ty, alloca, name="val")
///
///   inspect(load, content="  %val = load i32, ptr %temp, align 4")
/// }
/// ```
pub fn IRBuilder::createLoad(
  self : Self,
  load_ty : &Type,
  ptr : &Value,
  name~ : String = "",
) -> LoadInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([ptr])
  check_type_context(self.get_context(), load_ty)
  let value_ref = @raw.llvm_build_load2(
    self.get_raw_ref(),
    load_ty.get_raw_type_ref(),
    ptr.get_raw_value_ref(),
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  LoadInst::from_raw(value_ref, self.get_insert_module())
}

///|
/// Creates a store of `value` through `ptr`.
///
/// **Preconditions:** The builder must be positioned; `ptr` must address storage
/// compatible with `value.getType()` in the same context/module. LLVM 19 opaque
/// pointers do not encode this relationship.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `UnsetPosition` or `ValueTypeError` when `ptr` is not a
/// pointer.
///
/// **Notes:** Alignment is inferred by LLVM; volatility and atomic ordering are
/// not exposed by this constructor.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(ctx.getVoidTy(), [])
///
///   let fval = mod.addFunction(fty, "store_demo")
///   let bb = fval.addBasicBlock(name="entry")
///
///   builder.setInsertPoint(bb)
///   let alloca = builder.createAlloca(i32_ty, name="temp")
///   let const_val = ctx.getConstInt32(42)
///   let store = builder.createStore(const_val, alloca)
///
///   inspect(store, content="  store i32 42, ptr %temp, align 4")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createStore(
  self : Self,
  value : &Value,
  ptr : &Value,
  loc~ : SourceLoc,
) -> StoreInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([value, ptr])
  guard ptr.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createStore`, pointer value's type is not a pointer type
      ),
    )
  }
  StoreInst::from_raw(
    @raw.llvm_build_store(
      self.get_raw_ref(),
      value.get_raw_value_ref(),
      ptr.get_raw_value_ref(),
    ),
    self.get_insert_module(),
  )
}

///|
/// `icmp` accepts two integers of the same bit width or two pointers in the same
/// address space, matching LLVM's operand rules for integer comparisons.
fn type_check_during_create_icmp(
  lhs : &Value,
  rhs : &Value,
  loc : SourceLoc,
) -> Unit raise {
  match (lhs.getType().asTypeEnum(), rhs.getType().asTypeEnum()) {
    (PointerType(left), PointerType(right)) =>
      if left.getAddressSpace() != right.getAddressSpace() {
        raise ValueTypeError(
          (
            $| loc: \{loc}:
            $| Misuse IRBuilder::createICmp, pointer operands are in different address spaces
          ),
        )
      }
    (PointerType(_), _) | (_, PointerType(_)) =>
      raise ValueTypeError(
        (
          $| loc: \{loc}:
          $| Misuse IRBuilder::createICmp, a pointer can only be compared with another pointer
        ),
      )
    _ => type_check_during_create_int_binary(lhs, rhs, "createICmp", loc)
  }
}

///|
fn type_check_during_create_int_binary(
  lhs : &Value,
  rhs : &Value,
  fname : String,
  loc : SourceLoc,
) -> Unit raise {
  guard lhs.getType().tryAsIntType() is Some(lhs_ty) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse IRBuilder::\{fname}, left hand side value's type is not an integer type
      ),
    )
  }
  guard rhs.getType().tryAsIntType() is Some(rhs_ty) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse IRBuilder::\{fname}, right hand side value's type is not an integer type
      ),
    )
  }
  guard lhs_ty.getBitWidth() == rhs_ty.getBitWidth() else {
    raise BitwidthError(
      (
        $| loc: \{loc}:
        $| Misuse IRBuilder::\{fname}, left hand side and right hand side values' bitwidths do not match
      ),
    )
  }
}

///|
fn type_check_during_create_float_binary(
  lhs : &Value,
  rhs : &Value,
  fname : String,
  loc : SourceLoc,
) -> Unit raise {
  guard lhs.getType().tryAsFPType() is Some(lhs_ty) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse IRBuilder::\{fname}, left hand side value's type is not an integer type",
      ),
    )
  }
  guard rhs.getType().tryAsFPType() is Some(rhs_ty) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse IRBuilder::\{fname}, right hand side value's type is not an integer type",
      ),
    )
  }
  guard lhs_ty.getBitWidth() == rhs_ty.getBitWidth() else {
    raise BitwidthError(
      (
        $| loc: \{loc}:
        $| Misuse IRBuilder::\{fname}, left hand side and right hand side values' bitwidths do not match",
      ),
    )
  }
}

///|
/// Create an Add Instruction
///
/// **Note:**
/// 
/// This creates an integer addition instruction. Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   inspect(add, content="  %sum = add i32 %0, %1")
///   assert_true(add.asValueEnum() is BinaryInst(_))
///
///   let one = ctx.getConstInt32(1)
///   let two = ctx.getConstInt32(2)
///   let three = builder.createAdd(one, two)
///   inspect(three, content="i32 3")
///   assert_true(three.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createAdd(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createAdd", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_add(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an NSW Add Instruction
///
/// **Note:**
/// 
/// Creates integer addition with LLVM's no-signed-wrap promise.
///
/// **Preconditions:** Operands must be same-width integers. If signed addition
/// overflows, the result is poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "nsw_add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createNSWAdd(arg1, arg2, name="sum")
///   inspect(add, content="  %sum = add nsw i32 %0, %1")
///   assert_true(add.asValueEnum() is BinaryInst(_))
///
///   let one = ctx.getConstInt32(1)
///   let two = ctx.getConstInt32(2)
///   let three = builder.createNSWAdd(one, two)
///   inspect(three, content="i32 3")
///   assert_true(three.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createNSWAdd(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createNSWAdd", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_nsw_add(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an NUW Add Instruction
///
/// **Note:**
/// 
/// Creates integer addition with LLVM's no-unsigned-wrap promise.
///
/// **Preconditions:** Operands must be same-width integers. If unsigned addition
/// overflows, the result is poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "nuw_add_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let add = builder.createNUWAdd(arg1, arg2, name="sum")
///   inspect(add, content="  %sum = add nuw i32 %0, %1")
///   assert_true(add.asValueEnum() is BinaryInst(_))
///
///   let one = ctx.getConstInt32(1)
///   let two = ctx.getConstInt32(2)
///   let three = builder.createNUWAdd(one, two)
///   inspect(three, content="i32 3")
///   assert_true(three.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createNUWAdd(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createNUWAdd", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_nuw_add(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create a Sub Instruction
///
/// **Note:**
/// 
/// This creates an integer subtraction instruction. Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "sub_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let sub = builder.createSub(arg1, arg2, name="diff")
///   inspect(sub, content="  %diff = sub i32 %0, %1")
///   assert_true(sub.asValueEnum() is BinaryInst(_))
///
///   let five = ctx.getConstInt32(5)
///   let two = ctx.getConstInt32(2)
///   let three = builder.createSub(five, two)
///   inspect(three, content="i32 3")
///   assert_true(three.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createSub(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createSub", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_sub(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an NSW Sub Instruction
///
/// **Note:**
/// 
/// Creates integer subtraction with LLVM's no-signed-wrap promise.
///
/// **Preconditions:** Operands must be same-width integers. If signed
/// subtraction overflows, the result is poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "nsw_sub_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let sub = builder.createNSWSub(arg1, arg2, name="diff")
///   inspect(sub, content="  %diff = sub nsw i32 %0, %1")
///   assert_true(sub.asValueEnum() is BinaryInst(_))
///
///   let five = ctx.getConstInt32(5)
///   let two = ctx.getConstInt32(2)
///   let three = builder.createNSWSub(five, two)
///   inspect(three, content="i32 3")
///   assert_true(three.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createNSWSub(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createNSWSub", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_nsw_sub(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an NUW Sub Instruction
///
/// **Note:**
/// 
/// Creates integer subtraction with LLVM's no-unsigned-wrap promise.
///
/// **Preconditions:** Operands must be same-width integers. If unsigned
/// subtraction overflows, the result is poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "nuw_sub_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let sub = builder.createNUWSub(arg1, arg2, name="diff")
///   inspect(sub, content="  %diff = sub nuw i32 %0, %1")
///   assert_true(sub.asValueEnum() is BinaryInst(_))
///
///   let five = ctx.getConstInt32(5)
///   let two = ctx.getConstInt32(2)
///   let three = builder.createNUWSub(five, two)
///   inspect(three, content="i32 3")
///   assert_true(three.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createNUWSub(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createNUWSub", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_nuw_sub(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create a Mul Instruction
///
/// **Note:**
/// 
/// This creates an integer multiplication instruction. Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "mul_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let mul = builder.createMul(arg1, arg2, name="product")
///   inspect(mul, content="  %product = mul i32 %0, %1")
///   assert_true(mul.asValueEnum() is BinaryInst(_))
///
///   let three = ctx.getConstInt32(3)
///   let four = ctx.getConstInt32(4)
///   let twelve = builder.createMul(three, four)
///   inspect(twelve, content="i32 12")
///   assert_true(twelve.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createMul(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createMul", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_mul(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an NSW Mul Instruction
///
/// **Note:**
/// 
/// Creates integer multiplication with LLVM's no-signed-wrap promise.
///
/// **Preconditions:** Operands must be same-width integers. If signed
/// multiplication overflows, the result is poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "nsw_mul_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let mul = builder.createNSWMul(arg1, arg2, name="product")
///   inspect(mul, content="  %product = mul nsw i32 %0, %1")
///   assert_true(mul.asValueEnum() is BinaryInst(_))
///
///   let three = ctx.getConstInt32(3)
///   let four = ctx.getConstInt32(4)
///   let twelve = builder.createNSWMul(three, four)
///   inspect(twelve, content="i32 12")
///   assert_true(twelve.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createNSWMul(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createNSWMul", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_nsw_mul(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an NUW Mul Instruction
///
/// **Note:**
/// 
/// Creates integer multiplication with LLVM's no-unsigned-wrap promise.
///
/// **Preconditions:** Operands must be same-width integers. If unsigned
/// multiplication overflows, the result is poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "nuw_mul_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let mul = builder.createNUWMul(arg1, arg2, name="product")
///   inspect(mul, content="  %product = mul nuw i32 %0, %1")
///   assert_true(mul.asValueEnum() is BinaryInst(_))
///
///   let three = ctx.getConstInt32(3)
///   let four = ctx.getConstInt32(4)
///   let twelve = builder.createNUWMul(three, four)
///   inspect(twelve, content="i32 12")
///   assert_true(twelve.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createNUWMul(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createNUWMul", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_nuw_mul(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create a UDiv Instruction
///
/// **Note:**
/// 
/// This creates an unsigned integer division instruction. 
/// Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "udiv_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let div = builder.createUDiv(arg1, arg2, name="quotient")
///   inspect(div, content="  %quotient = udiv i32 %0, %1")
///   assert_true(div.asValueEnum() is BinaryInst(_))
///
///   let twelve = ctx.getConstInt32(12)
///   let three = ctx.getConstInt32(3)
///   let four = builder.createUDiv(twelve, three)
///   inspect(four, content="i32 4")
///   assert_true(four.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createUDiv(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createUDiv", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_u_div(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an SDiv Instruction
///
/// **Note:**
/// 
/// This creates a signed integer division instruction.
/// Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "sdiv_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let div = builder.createSDiv(arg1, arg2, name="quotient")
///   inspect(div, content="  %quotient = sdiv i32 %0, %1")
///   assert_true(div.asValueEnum() is BinaryInst(_))
///
///   let twelve = ctx.getConstInt32(12)
///   let three = ctx.getConstInt32(3)
///   let four = builder.createSDiv(twelve, three)
///   inspect(four, content="i32 4")
///   assert_true(four.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createSDiv(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createSDiv", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_s_div(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an Exact UDiv Instruction
///
/// **Note:**
/// 
/// This creates an exact unsigned integer division instruction.
/// Both operands must be integer types with the same bitwidth.
/// The `exact` promise requires a zero remainder; violating it yields poison.
/// Division by zero also yields poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "exact_udiv_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let div = builder.createExactUDiv(arg1, arg2, name="quotient")
///   inspect(div, content="  %quotient = udiv exact i32 %0, %1")
///   assert_true(div.asValueEnum() is BinaryInst(_))
///
///   let twelve = ctx.getConstInt32(12)
///   let three = ctx.getConstInt32(3)
///   let four = builder.createExactUDiv(twelve, three)
///   inspect(four, content="i32 4")
///   assert_true(four.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createExactUDiv(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createExactUDiv", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_exact_u_div(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an Exact SDiv Instruction
///
/// **Note:**
/// 
/// This creates an exact signed integer division instruction. Both operands must be integer types with the same bitwidth.
/// The `exact` promise requires a zero remainder; violating it yields poison.
/// Division by zero and signed minimum divided by `-1` also yield poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "exact_sdiv_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let div = builder.createExactSDiv(arg1, arg2, name="quotient")
///   inspect(div, content="  %quotient = sdiv exact i32 %0, %1")
///   assert_true(div.asValueEnum() is BinaryInst(_))
///
///   let twelve = ctx.getConstInt32(12)
///   let three = ctx.getConstInt32(3)
///   let four = builder.createExactSDiv(twelve, three)
///   inspect(four, content="i32 4")
///   assert_true(four.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createExactSDiv(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createExactSDiv", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_exact_s_div(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create a URem Instruction
///
/// **Note:**
/// 
/// This creates an unsigned integer remainder instruction. Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "urem_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let rem = builder.createURem(arg1, arg2, name="remainder")
///   inspect(rem, content="  %remainder = urem i32 %0, %1")
///   assert_true(rem.asValueEnum() is BinaryInst(_))
///
///   let thirteen = ctx.getConstInt32(13)
///   let five = ctx.getConstInt32(5)
///   let three = builder.createURem(thirteen, five)
///   inspect(three, content="i32 3")
///   assert_true(three.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createURem(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createURem", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_u_rem(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an SRem Instruction
///
/// **Note:**
/// 
/// This creates a signed integer remainder instruction. Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "srem_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let rem = builder.createSRem(arg1, arg2, name="remainder")
///   inspect(rem, content="  %remainder = srem i32 %0, %1")
///   assert_true(rem.asValueEnum() is BinaryInst(_))
///
///   let thirteen = ctx.getConstInt32(13)
///   let five = ctx.getConstInt32(5)
///   let three = builder.createSRem(thirteen, five)
///   inspect(three, content="i32 3")
///   assert_true(three.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createSRem(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createSRem", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_s_rem(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an FAdd Instruction
///
/// **Note:**
/// 
/// This creates a floating-point addition instruction.
/// Both operands must be floating-point types with the same bitwidth.
///
/// **Fast Math Flags:**
///
/// Allowed Fast Math Flags:
/// 1. `AllowReassoc`
/// 2. `AllowContract`
/// 3. `NoNaNs`
/// 4. `NoInfs`
/// 5. `NoSignedZeros`
/// 6. `AllowReciprocal`
/// 7. `ApproxFunc`
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
///   let fval = mod.addFunction(fty, "fadd_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fadd = builder.createFAdd(arg1, arg2, name="sum")
///   inspect(fadd, content="  %sum = fadd float %0, %1")
///   assert_true(fadd.asValueEnum() is BinaryInst(_))
///
///   let one = ctx.getConstFloat(1.0)
///   let two = ctx.getConstFloat(2.0)
///   let three = builder.createFAdd(one, two)
///   inspect(three, content="float 3.000000e+00")
///   assert_true(three.asValueEnum() is ConstantFP(_))
///
///   let nnan_fadd = builder.createFAdd(arg1, arg2, name="sum_nnan", fast_math=[
///     NoNaNs,
///   ])
///   inspect(nnan_fadd, content="  %sum_nnan = fadd nnan float %0, %1")
///
///   let ninf_fadd = builder.createFAdd(arg1, arg2, name="sum_ninf", fast_math=[
///     NoInfs,
///   ])
///   inspect(ninf_fadd, content="  %sum_ninf = fadd ninf float %0, %1")
///
///   let nnan_ninf_fadd = builder.createFAdd(arg1, arg2, name="sum_nnan_ninf", fast_math=[
///     NoNaNs,
///     NoInfs,
///   ])
///   inspect(
///     nnan_ninf_fadd,
///     content="  %sum_nnan_ninf = fadd nnan ninf float %0, %1",
///   )
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFAdd(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  fast_math~ : Array[FastMathFlags] = [],
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_float_binary(lhs, rhs, "createFAdd", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_f_add(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => {
      let inst = BinaryInst::from_raw(res_valueref, self.get_insert_module())
      match fast_math {
        [] => ()
        flags =>
          flags.each(f => {
            @raw.llvm_set_fast_math_flags(
              (inst : &Value).get_raw_value_ref(),
              f.to_llvm(),
            )
          })
      }
      inst
    }
  }
}

///|
/// Create an FSub Instruction
///
/// **Note:**
/// 
/// This creates a floating-point subtraction instruction. Both operands must be floating-point types with the same bitwidth.
///
/// **Fast Math Flags:**
///
/// Allowed Fast Math Flags:
/// 1. `AllowReassoc`
/// 2. `AllowContract`
/// 3. `NoNaNs`
/// 4. `NoInfs`
/// 5. `NoSignedZeros`
/// 6. `AllowReciprocal`
/// 7. `ApproxFunc`
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
///   let fval = mod.addFunction(fty, "fsub_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fsub = builder.createFSub(arg1, arg2, name="diff")
///   inspect(fsub, content="  %diff = fsub float %0, %1")
///   assert_true(fsub.asValueEnum() is BinaryInst(_))
///
///   let five = ctx.getConstFloat(5.0)
///   let two = ctx.getConstFloat(2.0)
///   let three = builder.createFSub(five, two)
///   inspect(three, content="float 3.000000e+00")
///   assert_true(three.asValueEnum() is ConstantFP(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFSub(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  fast_math~ : Array[FastMathFlags] = [],
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_float_binary(lhs, rhs, "createFSub", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_f_sub(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => {
      let inst = BinaryInst::from_raw(res_valueref, self.get_insert_module())
      match fast_math {
        [] => ()
        flags =>
          flags.each(f => {
            @raw.llvm_set_fast_math_flags(
              (inst : &Value).get_raw_value_ref(),
              f.to_llvm(),
            )
          })
      }
      inst
    }
  }
}

///|
/// Create an FMul Instruction
///
/// **Note:**
/// 
/// This creates a floating-point multiplication instruction. Both operands must be floating-point types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
///   let fval = mod.addFunction(fty, "fmul_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fmul = builder.createFMul(arg1, arg2, name="product")
///   inspect(fmul, content="  %product = fmul float %0, %1")
///   assert_true(fmul.asValueEnum() is BinaryInst(_))
///
///   let three = ctx.getConstFloat(3.0)
///   let four = ctx.getConstFloat(4.0)
///   let twelve = builder.createFMul(three, four)
///   inspect(twelve, content="float 1.200000e+01")
///   assert_true(twelve.asValueEnum() is ConstantFP(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFMul(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_float_binary(lhs, rhs, "createFMul", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_f_mul(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an FDiv Instruction
///
/// **Note:**
/// 
/// This creates a floating-point division instruction. Both operands must be floating-point types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
///   let fval = mod.addFunction(fty, "fdiv_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fdiv = builder.createFDiv(arg1, arg2, name="quotient")
///   inspect(fdiv, content="  %quotient = fdiv float %0, %1")
///   assert_true(fdiv.asValueEnum() is BinaryInst(_))
///
///   let eight = ctx.getConstFloat(8.0)
///   let two = ctx.getConstFloat(2.0)
///   let four = builder.createFDiv(eight, two)
///   inspect(four, content="float 4.000000e+00")
///   assert_true(four.asValueEnum() is ConstantFP(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFDiv(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_float_binary(lhs, rhs, "createFDiv", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_f_div(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an FRem Instruction
///
/// **Note:**
/// 
/// This creates a floating-point remainder instruction. Both operands must be floating-point types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///
///   let fval = mod.addFunction(fty, "frem_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let frem = builder.createFRem(arg1, arg2, name="remainder")
///   inspect(frem, content="  %remainder = frem float %0, %1")
///   assert_true(frem.asValueEnum() is BinaryInst(_))
///
///   let five_and_half = ctx.getConstFloat(5.5)
///   let two = ctx.getConstFloat(2.0)
///   let one_and_half = builder.createFRem(five_and_half, two)
///   inspect(one_and_half, content="float 1.500000e+00")
///   assert_true(one_and_half.asValueEnum() is ConstantFP(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFRem(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_float_binary(lhs, rhs, "createFRem", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_f_rem(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an FNeg Instruction
///
/// **Note:**
/// 
/// This creates a floating-point negation instruction that negates a floating-point value.
/// The input value must be a floating-point type.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [f32_ty])
///
///   let fval = mod.addFunction(fty, "fneg_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fneg = builder.createFNeg(arg, name="negated")
///   inspect(fneg, content="  %negated = fneg float %0")
///   assert_true(fneg.asValueEnum() is UnaryInst(_))
///
///   let pos_val = ctx.getConstFloat(3.14)
///   let neg_val = builder.createFNeg(pos_val)
///   assert_true(neg_val.asValueEnum() is ConstantFP(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFNeg(
  self : Self,
  value : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([value])
  guard value.getType().tryAsFPType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}
        $| Misuse `IRBuilder::createFNeg`, value is not a floating-point type, it is \{value.getType()}"
      ),
    )
  }
  let value_ref = value.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_f_neg(self.get_raw_ref(), value_ref, name) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => UnaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an And Instruction
///
/// **Note:**
/// 
/// This creates a bitwise AND instruction. Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "and_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let and_result = builder.createAnd(arg1, arg2, name="result")
///   inspect(and_result, content="  %result = and i32 %0, %1")
///   assert_true(and_result.asValueEnum() is BinaryInst(_))
///
///   let val1 = ctx.getConstInt32(12) // 1100 in binary
///   let val2 = ctx.getConstInt32(10) // 1010 in binary
///   let result = builder.createAnd(val1, val2) // 1000 in binary = 8
///   inspect(result, content="i32 8")
///   assert_true(result.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createAnd(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createAnd", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_and(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an Or Instruction
///
/// **Note:**
/// 
/// This creates a bitwise OR instruction. Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "or_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let or_result = builder.createOr(arg1, arg2, name="result")
///   inspect(or_result, content="  %result = or i32 %0, %1")
///   assert_true(or_result.asValueEnum() is BinaryInst(_))
///
///   let val1 = ctx.getConstInt32(12) // 1100 in binary
///   let val2 = ctx.getConstInt32(10) // 1010 in binary
///   let result = builder.createOr(val1, val2) // 1110 in binary = 14
///   inspect(result, content="i32 14")
///   assert_true(result.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createOr(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createOr", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_or(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an Xor Instruction
///
/// **Note:**
/// 
/// This creates a bitwise XOR instruction. Both operands must be integer types with the same bitwidth.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "xor_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let xor_result = builder.createXor(arg1, arg2, name="result")
///   inspect(xor_result, content="  %result = xor i32 %0, %1")
///   assert_true(xor_result.asValueEnum() is BinaryInst(_))
///
///   let val1 = ctx.getConstInt32(12) // 1100 in binary
///   let val2 = ctx.getConstInt32(10) // 1010 in binary
///   let result = builder.createXor(val1, val2) // 0110 in binary = 6
///   inspect(result, content="i32 6")
///   assert_true(result.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createXor(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createXor", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_xor(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create a Not Instruction
///
/// **Note:**
/// 
/// This creates a bitwise NOT instruction that performs bitwise negation on an integer value.
/// The input value must be an integer type. LLVM implements NOT as `xor val, -1`.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "not_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let not_result = builder.createNot(arg, name="inverted")
///   inspect(not_result, content="  %inverted = xor i32 %0, -1")
///   assert_true(not_result.asValueEnum() is BinaryInst(_))
///
///   let val = ctx.getConstInt32(12) // 1100 in binary
///   let result = builder.createNot(val) // ...11110011 (inverted)
///   inspect(result, content="i32 -13")
///   assert_true(result.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createNot(
  self : Self,
  value : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([value])
  guard value.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createNot`, value is not an integer type, it is \{value.getType()}
      ),
    )
  }
  let value_ref = value.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_not(self.get_raw_ref(), value_ref, name) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  // Note: It is correct, llvm has no `not` instruction,
  // it will actually generate a `xor`, use `xor val, -1`
  // to represent a bitwise NOT operation.
  // so it is BinaryInst, not UnaryInst.
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create a Shl Instruction
///
/// **Note:**
/// 
/// Creates an integer left shift. Operands must be same-width integers and the
/// shift amount must be less than the bit width; an oversized amount yields
/// poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "shl_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let shl_result = builder.createShl(arg1, arg2, name="result")
///   inspect(shl_result, content="  %result = shl i32 %0, %1")
///   assert_true(shl_result.asValueEnum() is BinaryInst(_))
///
///   let val = ctx.getConstInt32(5) // 101 in binary
///   let shift = ctx.getConstInt32(2) // shift left by 2
///   let result = builder.createShl(val, shift) // 10100 in binary = 20
///   inspect(result, content="i32 20")
///   assert_true(result.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createShl(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createShl", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_shl(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an LShr Instruction
///
/// **Note:**
/// 
/// Creates a zero-filling logical right shift. Operands must be same-width
/// integers and the shift amount must be less than the bit width; an oversized
/// amount yields poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "lshr_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let lshr_result = builder.createLShr(arg1, arg2, name="result")
///   inspect(lshr_result, content="  %result = lshr i32 %0, %1")
///   assert_true(lshr_result.asValueEnum() is BinaryInst(_))
///
///   let twenty = ctx.getConstInt32(20) // 10100 in binary
///   let two = ctx.getConstInt32(2) // shift right by 2
///   let five = builder.createLShr(twenty, two) // 101 in binary = 5
///   inspect(five, content="i32 5")
///   assert_true(five.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createLShr(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createLShr", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_l_shr(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an AShr Instruction
///
/// **Note:**
/// 
/// Creates a sign-filling arithmetic right shift. Operands must be same-width
/// integers and the shift amount must be less than the bit width; an oversized
/// amount yields poison.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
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
///   let fval = mod.addFunction(fty, "ashr_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg1 = fval.getArg(0).unwrap()
///   let arg2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let ashr_result = builder.createAShr(arg1, arg2, name="result")
///   inspect(ashr_result, content="  %result = ashr i32 %0, %1")
///   assert_true(ashr_result.asValueEnum() is BinaryInst(_))
///
///   let twenty = ctx.getConstInt32(20) // 10100 in binary
///   let two = ctx.getConstInt32(2) // shift right by 2
///   let five = builder.createAShr(twenty, two) // 101 in binary = 5
///   inspect(five, content="i32 5")
///   assert_true(five.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createAShr(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_int_binary(lhs, rhs, "createAShr", loc)
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_a_shr(
    self.get_raw_ref(),
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create a PtrDiff Instruction
///
/// **Note:**
/// 
/// Computes the signed distance from `rhs` to `lhs` in units of `elemTy`.
///
/// **Preconditions:** Both operands must be pointers in a compatible address
/// space, `elemTy` must be sized, and the byte difference must be exactly
/// divisible by its target allocation size. Meaningful pointer subtraction also
/// requires addresses within a compatible allocated object. The module must
/// carry the intended target data layout.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let ptr_ty = ctx.getPtrTy()
///   let fty = ctx.getFunctionType(i32_ty, [ptr_ty, ptr_ty])
///
///   let fval = mod.addFunction(fty, "ptrdiff_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let ptr1 = fval.getArg(0).unwrap()
///   let ptr2 = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let diff = builder.createPtrDiff(i32_ty, ptr1, ptr2, name="diff")
///
///   inspect(
///     diff,
///     content="  %diff = sdiv exact i64 %4, ptrtoint (ptr getelementptr (i32, ptr null, i32 1) to i64)",
///   )
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createPtrDiff(
  self : Self,
  elemTy : &Type,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  check_type_context(self.get_context(), elemTy)
  guard lhs.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createPtrDiff`, lhs is not a pointer type, it is \{lhs.getType()}
      ),
    )
  }
  guard rhs.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createPtrDiff`, rhs is not a pointer type, it is \{rhs.getType()}
      ),
    )
  }
  let elem_ty_ref = elemTy.get_raw_type_ref()
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_ptr_diff2(
    self.get_raw_ref(),
    elem_ty_ref,
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  if @raw.llvm_is_constant(res_valueref) {
    self.wrap_constant(res_valueref)
  } else {
    BinaryInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Creates an integer comparison using `pred`.
///
/// **Parameters:**
///
/// - `pred`: Selects equality, signed ordering, or unsigned ordering.
/// - `lhs`, `rhs`: Same-width integer operands.
/// - `name`: Optional LLVM instruction name; it must not contain NUL.
///
/// **Returns:**
///
/// A constant `i1` when LLVM folds constant operands, otherwise an `ICmpInst`.
///
/// **Notes:**
///
/// Signed predicates (`SGT`, `SGE`, `SLT`, `SLE`) interpret the high bit as a
/// sign bit. Unsigned predicates (`UGT`, `UGE`, `ULT`, `ULE`) do not. Equality
/// predicates have no signedness. The builder must have an insertion point.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///   let fval = mod.addFunction(fty, "icmp_demo")
///
///   let bb = fval.addBasicBlock(name="entry")
///   let arg0 = fval.getArg(0).unwrap()
///   let arg1 = fval.getArg(1).unwrap()
///   builder.setInsertPoint(bb)
///
///   let eq_cmp = builder.createICmp(IntPredicate::EQ, arg0, arg1, name="eq_cmp")
///   inspect(eq_cmp, content="  %eq_cmp = icmp eq i32 %0, %1")
///   assert_true(eq_cmp.asValueEnum() is ICmpInst(_))
///
///   let val1 = ctx.getConstInt32(5)
///   let val2 = ctx.getConstInt32(5)
///   let result = builder.createICmpEQ(val1, val2)
///   inspect(result, content="i1 true")
///   assert_true(result.asValueEnum() is ConstantInt(_))
///
///   let ne_cmp = builder.createICmpNE(arg0, arg1, name="ne_cmp")
///   inspect(ne_cmp, content="  %ne_cmp = icmp ne i32 %0, %1")
///
///   let sgt_cmp = builder.createICmpSGT(arg0, arg1, name="sgt_cmp")
///   inspect(sgt_cmp, content="  %sgt_cmp = icmp sgt i32 %0, %1")
///
///   let sge_cmp = builder.createICmpSGE(arg0, arg1, name="sge_cmp")
///   inspect(sge_cmp, content="  %sge_cmp = icmp sge i32 %0, %1")
///
///   let slt_cmp = builder.createICmpSLT(arg0, arg1, name="slt_cmp")
///   inspect(slt_cmp, content="  %slt_cmp = icmp slt i32 %0, %1")
///
///   let sle_cmp = builder.createICmpSLE(arg0, arg1, name="sle_cmp")
///   inspect(sle_cmp, content="  %sle_cmp = icmp sle i32 %0, %1")
///
///   let ugt_cmp = builder.createICmpUGT(arg0, arg1, name="ugt_cmp")
///   inspect(ugt_cmp, content="  %ugt_cmp = icmp ugt i32 %0, %1")
///
///   let uge_cmp = builder.createICmpUGE(arg0, arg1, name="uge_cmp")
///   inspect(uge_cmp, content="  %uge_cmp = icmp uge i32 %0, %1")
///
///   let ult_cmp = builder.createICmpULT(arg0, arg1, name="ult_cmp")
///   inspect(ult_cmp, content="  %ult_cmp = icmp ult i32 %0, %1")
///
///   let ule_cmp = builder.createICmpULE(arg0, arg1, name="ule_cmp")
///   inspect(ule_cmp, content="  %ule_cmp = icmp ule i32 %0, %1")
///
///   // Pointers compare with pointers, for example against null.
///   let ptr_ty = ctx.getPtrTy()
///   let slot = builder.createAlloca(ptr_ty, name="slot")
///   let loaded = builder.createLoad(ptr_ty, slot, name="loaded")
///   let null = ctx.getConstPointerNull(ptr_ty)
///   let present = builder.createICmpNE(loaded, null, name="present")
///   inspect(present, content="  %present = icmp ne ptr %loaded, null")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createICmp(
  self : Self,
  pred : IntPredicate,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_icmp(lhs, rhs, loc)
  let pred = pred.to_llvm_int_predicate()
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_icmp(
    self.get_raw_ref(),
    pred,
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => ICmpInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Create an Integer Compare for Equality Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(EQ, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpEQ(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(EQ, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Non-Equality Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(NE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpNE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(NE, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Signed Greater Than Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(SGT, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpSGT(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(SGT, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Signed Greater Than or Equal Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(SGE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpSGE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(SGE, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Signed Less Than Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(SLT, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpSLT(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(SLT, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Signed Less Than or Equal Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(SLE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpSLE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(SLE, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Unsigned Greater Than Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(UGT, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpUGT(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(UGT, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Unsigned Greater Than or Equal Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(UGE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpUGE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(UGE, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Unsigned Less Than Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(ULT, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpULT(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(ULT, lhs, rhs, name~, loc~)
}

///|
/// Create an Integer Compare for Unsigned Less Than or Equal Instruction.
///
/// It's equivalent to `IRBuilder::createICmp(ULE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createICmpULE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createICmp(ULE, lhs, rhs, name~, loc~)
}

///|
/// Creates a floating-point comparison using `pred`.
///
/// **Parameters:**
///
/// - `pred`: Selects an ordered or unordered floating-point relation.
/// - `lhs`, `rhs`: Same-width floating-point operands.
/// - `name`: Optional LLVM instruction name; it must not contain NUL.
///
/// **Returns:**
///
/// A constant `i1` when LLVM folds constant operands, otherwise an `FCmpInst`.
///
/// **Notes:**
///
/// An ordered predicate is false if either operand is NaN. An unordered
/// predicate is true if either operand is NaN. `ORD` tests that neither operand
/// is NaN, while `UNO` is available through `createFCmp` and tests the opposite.
/// The builder must have an insertion point.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [f32_ty, f32_ty])
///   let fval = mod.addFunction(fty, "fcmp_demo")
///
///   let bb = fval.addBasicBlock(name="entry")
///   let arg0 = fval.getArg(0).unwrap()
///   let arg1 = fval.getArg(1).unwrap()
///   builder.setInsertPoint(bb)
///
///   let oeq_cmp = builder.createFCmp(
///     FloatPredicate::OEQ,
///     arg0,
///     arg1,
///     name="oeq_cmp",
///   )
///   inspect(oeq_cmp, content="  %oeq_cmp = fcmp oeq float %0, %1")
///   assert_true(oeq_cmp.asValueEnum() is FCmpInst(_))
///
///   let val1 = ctx.getConstFloat(3.14)
///   let val2 = ctx.getConstFloat(3.14)
///   let result = builder.createFCmpOEQ(val1, val2)
///   inspect(result, content="i1 true")
///   assert_true(result.asValueEnum() is ConstantInt(_))
///
///   let ogt_cmp = builder.createFCmpOGT(arg0, arg1, name="ogt_cmp")
///   inspect(ogt_cmp, content="  %ogt_cmp = fcmp ogt float %0, %1")
///
///   let oge_cmp = builder.createFCmpOGE(arg0, arg1, name="oge_cmp")
///   inspect(oge_cmp, content="  %oge_cmp = fcmp oge float %0, %1")
///
///   let olt_cmp = builder.createFCmpOLT(arg0, arg1, name="olt_cmp")
///   inspect(olt_cmp, content="  %olt_cmp = fcmp olt float %0, %1")
///
///   let ole_cmp = builder.createFCmpOLE(arg0, arg1, name="ole_cmp")
///   inspect(ole_cmp, content="  %ole_cmp = fcmp ole float %0, %1")
///
///   let one_cmp = builder.createFCmpONE(arg0, arg1, name="one_cmp")
///   inspect(one_cmp, content="  %one_cmp = fcmp one float %0, %1")
///
///   let ord_cmp = builder.createFCmpORD(arg0, arg1, name="ord_cmp")
///   inspect(ord_cmp, content="  %ord_cmp = fcmp ord float %0, %1")
///
///   let ueq_cmp = builder.createFCmpUEQ(arg0, arg1, name="ueq_cmp")
///   inspect(ueq_cmp, content="  %ueq_cmp = fcmp ueq float %0, %1")
///
///   let ugt_cmp = builder.createFCmpUGT(arg0, arg1, name="ugt_cmp")
///   inspect(ugt_cmp, content="  %ugt_cmp = fcmp ugt float %0, %1")
///
///   let uge_cmp = builder.createFCmpUGE(arg0, arg1, name="uge_cmp")
///   inspect(uge_cmp, content="  %uge_cmp = fcmp uge float %0, %1")
///
///   let ult_cmp = builder.createFCmpULT(arg0, arg1, name="ult_cmp")
///   inspect(ult_cmp, content="  %ult_cmp = fcmp ult float %0, %1")
///
///   let ule_cmp = builder.createFCmpULE(arg0, arg1, name="ule_cmp")
///   inspect(ule_cmp, content="  %ule_cmp = fcmp ule float %0, %1")
///
///   let une_cmp = builder.createFCmpUNE(arg0, arg1, name="une_cmp")
///   inspect(une_cmp, content="  %une_cmp = fcmp une float %0, %1")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFCmp(
  self : Self,
  pred : FloatPredicate,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([lhs, rhs])
  type_check_during_create_float_binary(lhs, rhs, "createFCmp", loc)
  let pred = pred.to_llvm_float_predicate()
  let lhs_ref = lhs.get_raw_value_ref()
  let rhs_ref = rhs.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_fcmp(
    self.get_raw_ref(),
    pred,
    lhs_ref,
    rhs_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => FCmpInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Compares equal when both operands are ordered (not NaN).
///
/// It's equivalent to `IRBuilder::createFCmp(OEQ, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpOEQ(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(OEQ, lhs, rhs, name~, loc~)
}

///|
/// Compares greater-than when both operands are ordered (not NaN).
///
/// It's equivalent to `IRBuilder::createFCmp(OGT, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpOGT(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(OGT, lhs, rhs, name~, loc~)
}

///|
/// Compares greater-than-or-equal when both operands are ordered (not NaN).
///
/// It's equivalent to `IRBuilder::createFCmp(OGE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpOGE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(OGE, lhs, rhs, name~, loc~)
}

///|
/// Compares less-than when both operands are ordered (not NaN).
///
/// It's equivalent to `IRBuilder::createFCmp(OLT, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpOLT(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(OLT, lhs, rhs, name~, loc~)
}

///|
/// Compares less-than-or-equal when both operands are ordered (not NaN).
///
/// It's equivalent to `IRBuilder::createFCmp(OLE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpOLE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(OLE, lhs, rhs, name~, loc~)
}

///|
/// Compares not-equal when both operands are ordered (not NaN).
///
/// It's equivalent to `IRBuilder::createFCmp(ONE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpONE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(ONE, lhs, rhs, name~, loc~)
}

///|
/// Tests whether neither operand is NaN.
///
/// It's equivalent to `IRBuilder::createFCmp(ORD, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpORD(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(ORD, lhs, rhs, name~, loc~)
}

///|
/// Compares equal, or succeeds when either operand is NaN.
///
/// It's equivalent to `IRBuilder::createFCmp(UEQ, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpUEQ(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(UEQ, lhs, rhs, name~, loc~)
}

///|
/// Compares greater-than, or succeeds when either operand is NaN.
///
/// It's equivalent to `IRBuilder::createFCmp(UGT, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpUGT(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(UGT, lhs, rhs, name~, loc~)
}

///|
/// Compares greater-than-or-equal, or succeeds when either operand is NaN.
///
/// It's equivalent to `IRBuilder::createFCmp(UGE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpUGE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(UGE, lhs, rhs, name~, loc~)
}

///|
/// Compares less-than, or succeeds when either operand is NaN.
///
/// It's equivalent to `IRBuilder::createFCmp(ULT, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpULT(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(ULT, lhs, rhs, name~, loc~)
}

///|
/// Compares less-than-or-equal, or succeeds when either operand is NaN.
///
/// It's equivalent to `IRBuilder::createFCmp(ULE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpULE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(ULE, lhs, rhs, name~, loc~)
}

///|
/// Compares not-equal, or succeeds when either operand is NaN.
///
/// It's equivalent to `IRBuilder::createFCmp(UNE, lhs, rhs)`
#callsite(autofill(loc))
pub fn IRBuilder::createFCmpUNE(
  self : Self,
  lhs : &Value,
  rhs : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  self.createFCmp(UNE, lhs, rhs, name~, loc~)
}

///|
/// Truncates an integer by discarding its high-order bits.
///
/// `from` must be an integer and `to` must be a narrower integer type. This
/// wrapper validates the source kind but relies on LLVM for the width relation.
/// The builder must have an insertion point; `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i64_ty = ctx.getInt64Ty()
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i64_ty])
///
///   let fval = mod.addFunction(fty, "trunc_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let trunc = builder.createTrunc(arg, i32_ty, name="truncated")
///   inspect(trunc, content="  %truncated = trunc i64 %0 to i32")
///   assert_true(trunc.asValueEnum() is CastInst(_))
///
///   let big_val = ctx.getConstInt64(0x123456789L)
///   let small_val = builder.createTrunc(big_val, i32_ty)
///   inspect(small_val, content="i32 591751049")
///   assert_true(small_val.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createTrunc(
  self : Self,
  from : &Value,
  to : &IntegerType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createTrunc`, from must be an integer type
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_trunc(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Zero-extends an integer by adding high-order zero bits.
///
/// `from` must be an integer and `to` must be a wider integer type. This wrapper
/// validates the source kind but relies on LLVM for the width relation. The
/// builder must have an insertion point; `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let i64_ty = ctx.getInt64Ty()
///   let fty = ctx.getFunctionType(i64_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "zext_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let zext = builder.createZExt(arg, i64_ty, name="extended")
///   inspect(zext, content="  %extended = zext i32 %0 to i64")
///   assert_true(zext.asValueEnum() is CastInst(_))
///
///   let small_val = ctx.getConstInt32(42)
///   let big_val = builder.createZExt(small_val, i64_ty)
///   inspect(big_val, content="i64 42")
///   assert_true(big_val.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createZExt(
  self : Self,
  from : &Value,
  to : &IntegerType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createZExt`, from must be an integer type
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_z_ext(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Sign-extends an integer by replicating its sign bit.
///
/// `from` must be an integer and `to` must be a wider integer type. This wrapper
/// validates the source kind but relies on LLVM for the width relation. The
/// builder must have an insertion point; `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let i64_ty = ctx.getInt64Ty()
///   let fty = ctx.getFunctionType(i64_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "sext_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let sext = builder.createSExt(arg, i64_ty, name="extended")
///   inspect(sext, content="  %extended = sext i32 %0 to i64")
///   assert_true(sext.asValueEnum() is CastInst(_))
///
///   let small_val = ctx.getConstInt32(-42)
///   let big_val = builder.createSExt(small_val, i64_ty)
///   inspect(big_val, content="i64 -42")
///   assert_true(big_val.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createSExt(
  self : Self,
  from : &Value,
  to : &IntegerType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createSExt`, from must be an integer type
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_s_ext(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Converts a floating-point value to a narrower floating-point type.
///
/// The result is rounded to the destination format. `from` must be floating
/// point and `to` must be narrower. This wrapper validates the source kind but
/// relies on LLVM for the width relation. The builder must have an insertion
/// point; `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f64_ty = ctx.getDoubleTy()
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [f64_ty])
///
///   let fval = mod.addFunction(fty, "fptrunc_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fptrunc = builder.createFPTrunc(arg, f32_ty, name="truncated")
///   inspect(fptrunc, content="  %truncated = fptrunc double %0 to float")
///   assert_true(fptrunc.asValueEnum() is CastInst(_))
///
///   let big_val = ctx.getConstDouble(3.14159)
///   let small_val = builder.createFPTrunc(big_val, f32_ty)
///   assert_true(small_val.asValueEnum() is ConstantFP(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFPTrunc(
  self : Self,
  from : &Value,
  to : &FPType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsFPType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createFPTrunc`: 'from' must be a floating-point type"
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_fp_trunc(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Converts a floating-point value to a wider floating-point type.
///
/// `from` must be floating point and `to` must be wider. This wrapper validates
/// the source kind but relies on LLVM for the width relation. The builder must
/// have an insertion point; `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let f64_ty = ctx.getDoubleTy()
///   let fty = ctx.getFunctionType(f64_ty, [f32_ty])
///
///   let fval = mod.addFunction(fty, "fpext_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fpext = builder.createFPExt(arg, f64_ty, name="extended")
///
///   inspect(fpext, content="  %extended = fpext float %0 to double")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFPExt(
  self : Self,
  from : &Value,
  to : &FPType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsFPType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createFPExt`: 'from' must be a floating-point type"
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_fp_ext(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Converts a floating-point value to a signed integer, rounding toward zero.
///
/// A NaN or a value outside the destination's representable range produces
/// poison according to LLVM semantics. The builder must have an insertion point;
/// `from` must be floating point and `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [f32_ty])
///
///   let fval = mod.addFunction(fty, "fptosi_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fptosi = builder.createFPToSI(arg, i32_ty, name="converted")
///
///   inspect(fptosi, content="  %converted = fptosi float %0 to i32")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFPToSI(
  self : Self,
  from : &Value,
  to : &IntegerType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsFPType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createFPToSI`: 'from' must be a floating-point type"
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_fp_to_si(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Converts a floating-point value to an unsigned integer, rounding toward zero.
///
/// A NaN or a value outside the destination's representable range produces
/// poison according to LLVM semantics. The builder must have an insertion point;
/// `from` must be floating point and `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let f32_ty = ctx.getFloatTy()
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [f32_ty])
///
///   let fval = mod.addFunction(fty, "fptoui_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let fptoui = builder.createFPToUI(arg, i32_ty, name="converted")
///   inspect(fptoui, content="  %converted = fptoui float %0 to i32")
///   assert_true(fptoui.asValueEnum() is CastInst(_))
///
///   let float_val = ctx.getConstFloat(3.14)
///   let int_val = builder.createFPToUI(float_val, i32_ty)
///   inspect(int_val, content="i32 3")
///   assert_true(int_val.asValueEnum() is ConstantInt(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFPToUI(
  self : Self,
  from : &Value,
  to : &IntegerType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsFPType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createFPToUI`: 'from' must be a floating-point type"
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_fp_to_ui(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Converts a signed integer to a floating-point value.
///
/// The conversion rounds when the destination format cannot represent the exact
/// integer. The builder must have an insertion point; `from` must be an integer
/// and `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "sitofp_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let sitofp = builder.createSIToFP(arg, f32_ty, name="converted")
///
///   inspect(sitofp, content="  %converted = sitofp i32 %0 to float")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createSIToFP(
  self : Self,
  from : &Value,
  to : &FPType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createSIToFP`: 'from' must be a integer type"
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_si_to_fp(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Converts an unsigned integer to a floating-point value.
///
/// The conversion rounds when the destination format cannot represent the exact
/// integer. The builder must have an insertion point; `from` must be an integer
/// and `name` must not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "uitofp_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let uitofp = builder.createUIToFP(arg, f32_ty, name="converted")
///   inspect(uitofp, content="  %converted = uitofp i32 %0 to float")
///   assert_true(uitofp.asValueEnum() is CastInst(_))
///
///   let int_val = ctx.getConstInt32(42)
///   let float_val = builder.createUIToFP(int_val, f32_ty)
///   assert_true(float_val.asValueEnum() is ConstantFP(_))
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createUIToFP(
  self : Self,
  from : &Value,
  to : &FPType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createUIToFP`: 'from' must be a integer type"
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_ui_to_fp(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Reinterprets a value's bits without changing those bits.
///
/// Source and destination must be non-aggregate first-class types of the same
/// bit size, or pointers in the same address space. This wrapper relies on LLVM
/// for those constraints. The builder must have an insertion point; `name` must
/// not contain NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
///
///
/// Constant-folded results are classified by their actual LLVM value kind;
/// expressions and global addresses retain their module dependency.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let f32_ty = ctx.getFloatTy()
///   let fty = ctx.getFunctionType(f32_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "bitcast_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let bitcast = builder.createBitCast(arg, f32_ty, name="bits")
///
///   inspect(bitcast, content="  %bits = bitcast i32 %0 to float")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createBitCast(
  self : Self,
  from : &Value,
  to : &Type,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  ignore(loc)
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_bit_cast(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  //CastInst::from_raw(res_valueref, self.get_insert_module())
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Converts an integer into a pointer in the context's default address space.
///
/// The builder must have an insertion point, `from` must be an integer, and
/// `name` must not contain NUL. The integer width need not equal the target
/// pointer width: LLVM zero-extends or truncates it as necessary.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i64_ty = ctx.getInt64Ty()
///   let ptr_ty = ctx.getPtrTy()
///   let fty = ctx.getFunctionType(ptr_ty, [i64_ty])
///
///   let fval = mod.addFunction(fty, "inttoptr_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let inttoptr = builder.createIntToPtr(arg, name="ptr")
///
///   inspect(inttoptr, content="  %ptr = inttoptr i64 %0 to ptr")
/// }
/// ```
pub fn IRBuilder::createIntToPtr(
  self : Self,
  from : &Value,
  name~ : String = "",
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  guard from.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      "Misuse `IRBuilder::createIntToPtr`, from must be an integer type",
    )
  }
  let ctx = from.getContext()
  let ptr_ty = ctx.getPtrTy()
  let to_ref = ptr_ty.get_raw_type_ref()
  let from_ref = from.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_int_to_ptr(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  if @raw.llvm_is_constant(res_valueref) {
    self.wrap_constant(res_valueref)
  } else {
    CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Converts a pointer into an integer of type `to`.
///
/// The builder must have an insertion point, `from` must be a pointer, and
/// `name` must not contain NUL. The result is zero-extended or truncated when
/// `to` differs from the target's pointer width.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i64_ty = ctx.getInt64Ty()
///   let ptr_ty = ctx.getPtrTy()
///   let fty = ctx.getFunctionType(i64_ty, [ptr_ty])
///
///   let fval = mod.addFunction(fty, "ptrtoint_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let ptrtoint = builder.createPtrToInt(arg, i64_ty, name="int_val")
///
///   inspect(ptrtoint, content="  %int_val = ptrtoint ptr %0 to i64")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createPtrToInt(
  self : Self,
  from : &Value,
  to : &IntegerType,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([from])
  check_type_context(self.get_context(), to)
  guard from.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createPtrToInt`, from must be a pointer type",
      ),
    )
  }
  let from_ref = from.get_raw_value_ref()
  let to_ref = (to : &Type).get_raw_type_ref()
  let res_valueref = @raw.llvm_build_ptr_to_int(
    self.get_raw_ref(),
    from_ref,
    to_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  if @raw.llvm_is_constant(res_valueref) {
    self.wrap_constant(res_valueref)
  } else {
    CastInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Computes the address of a subobject without dereferencing `ptr`.
///
/// Returns either an instruction or a folded constant/global address. Use
/// `asValueEnum` to obtain `GetElementPtrInst` before querying instruction-only
/// GEP properties. A constant result retains any referenced module.
///
/// **Parameters:**
///
/// - `ptr`: Base pointer. Its opaque pointer type does not encode the pointee.
/// - `pointeeType`: Source element type used to interpret the first index.
/// - `indices`: Integer indices describing the aggregate path.
/// - `name`: Optional LLVM instruction name; it must not contain NUL.
/// - `inbounds`: Adds LLVM's `inbounds` promise to the GEP.
///
/// **Notes:**
///
/// `pointeeType` and every index must describe a valid LLVM GEP path. This
/// wrapper checks only that `ptr` is a pointer and each index is an integer; LLVM
/// validates the remaining type relationship. Violating an `inbounds` promise
/// produces poison rather than a checked bounds error. The builder must have an
/// insertion point.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let array_ty = ctx.getArrayType(i32_ty, 10)
///   let ptr_ty = ctx.getPtrTy()
///   let fty = ctx.getFunctionType(ctx.getPtrTy(), [ptr_ty])
///
///   let fval = mod.addFunction(fty, "gep_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let arg = fval.getArg(0).unwrap()
///   let zero = ctx.getConstInt32(0)
///   let two = ctx.getConstInt32(2)
///
///   builder.setInsertPoint(bb)
///   let gep = builder.createGEP(
///     arg,
///     array_ty,
///     [zero, two],
///     name="elem_ptr",
///     inbounds=true,
///   )
///
///   inspect(
///     gep,
///     content="  %elem_ptr = getelementptr inbounds [10 x i32], ptr %0, i32 0, i32 2",
///   )
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createGEP(
  self : Self,
  ptr : &Value,
  pointeeType : &Type,
  indices : Array[&Value],
  name~ : String = "",
  inbounds~ : Bool = false,
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([ptr])
  self.check_value_owners(indices)
  check_type_context(self.get_context(), pointeeType)
  guard ptr.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createGEP`, ptr must be a pointer type"
      ),
    )
  }
  let ptr_ref = ptr.get_raw_value_ref()
  let pointee_ref = pointeeType.get_raw_type_ref()
  indices.each(v => {
    guard v.getType().tryAsIntType() is Some(_) else {
      raise ValueTypeError(
        "Misuse `IRBuilder::createGEP`, All indices must be integer types",
      )
    }
  })
  let indices_refs = indices.map(v => v.get_raw_value_ref())
  let res_valueref = if inbounds {
    @raw.llvm_build_in_bounds_gep2(
      self.get_raw_ref(),
      pointee_ref,
      ptr_ref,
      indices_refs,
      name,
    ) catch {
      @raw.EmbeddedNul => raise ContainsNul
    }
  } else {
    @raw.llvm_build_gep2(
      self.get_raw_ref(),
      pointee_ref,
      ptr_ref,
      indices_refs,
      name,
    ) catch {
      @raw.EmbeddedNul => raise ContainsNul
    }
  }
  if @raw.llvm_is_constant(res_valueref) {
    self.wrap_constant(res_valueref)
  } else {
    GetElementPtrInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Creates an unconditional branch to `dest`.
///
/// **Preconditions:** The builder's insertion block and `dest` must belong to the
/// same function. The insertion block must not already have a terminator.
///
/// **Side effects:** Terminates the current block and adds a CFG edge to `dest`.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let void_ty = ctx.getVoidTy()
///   let fty = ctx.getFunctionType(void_ty, [])
///
///   let fval = mod.addFunction(fty, "br_demo")
///   let entry_bb = fval.addBasicBlock(name="entry")
///   let target_bb = fval.addBasicBlock(name="target")
///
///   builder.setInsertPoint(entry_bb)
///   let br = builder.createBr(target_bb)
///
///   inspect(br, content="  br label %target")
/// }
/// ```
pub fn IRBuilder::createBr(self : Self, dest : BasicBlock) -> BranchInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([dest])
  let dest_ref = dest.get_raw_ref()
  let res_valueref = @raw.llvm_build_br(self.get_raw_ref(), dest_ref)
  BranchInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Creates a conditional branch to `trueDest` or `falseDest`.
///
/// **Preconditions:** `cond` must be `i1`. Both destinations and the builder's
/// insertion block must belong to the same function, and the insertion block
/// must not already have a terminator.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `ValueTypeError` when `cond` is not `i1`, or
/// `UnsetPosition` when the builder is unpositioned.
///
/// **Side effects:** Terminates the current block and adds two CFG edges.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i1_ty = ctx.getInt1Ty()
///   let void_ty = ctx.getVoidTy()
///   let fty = ctx.getFunctionType(void_ty, [i1_ty])
///
///   let fval = mod.addFunction(fty, "cond_br_demo")
///   let entry_bb = fval.addBasicBlock(name="entry")
///   let true_bb = fval.addBasicBlock(name="true_branch")
///   let false_bb = fval.addBasicBlock(name="false_branch")
///   let cond = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(entry_bb)
///   let cond_br = builder.createCondBr(cond, true_bb, false_bb)
///
///   inspect(
///     cond_br,
///     content="  br i1 %0, label %true_branch, label %false_branch",
///   )
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createCondBr(
  self : Self,
  cond : &Value,
  trueDest : BasicBlock,
  falseDest : BasicBlock,
  loc~ : SourceLoc,
) -> BranchInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([cond, trueDest, falseDest])
  guard cond.getType().tryAsIntTypeEnum() is Some(Int1Type(_)) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createCondBr`, cond must be i1 type
      ),
    )
  }
  let cond_ref = cond.get_raw_value_ref()
  let true_dest_ref = trueDest.get_raw_ref()
  let false_dest_ref = falseDest.get_raw_ref()
  let res_valueref = @raw.llvm_build_cond_br(
    self.get_raw_ref(),
    cond_ref,
    true_dest_ref,
    false_dest_ref,
  )
  BranchInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Selects `trueVal` when `cond` is true and `falseVal` otherwise.
///
/// **Preconditions:** `trueVal` and `falseVal` must have the same first-class
/// type and share a Context with `cond` and the insertion point.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `ValueTypeError` when `cond` is not `i1`, when LLVM folds
/// to a constant kind unsupported by the safe wrapper, or `UnsetPosition` when
/// the builder is unpositioned. An embedded NUL in `name` raises `ContainsNul`.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i1_ty = ctx.getInt1Ty()
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [i1_ty, i32_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "select_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let cond = fval.getArg(0).unwrap()
///   let true_val = fval.getArg(1).unwrap()
///   let false_val = fval.getArg(2).unwrap()
///
///   builder.setInsertPoint(bb)
///   let select = builder.createSelect(cond, true_val, false_val, name="result")
///
///   inspect(select, content="  %result = select i1 %0, i32 %1, i32 %2")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createSelect(
  self : Self,
  cond : &Value,
  trueVal : &Value,
  falseVal : &Value,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([cond, trueVal, falseVal])
  guard cond.getType().tryAsIntTypeEnum() is Some(Int1Type(_)) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createSelect`, cond must be i1 type",
      ),
    )
  }
  let cond_ref = cond.get_raw_value_ref()
  let true_val_ref = trueVal.get_raw_value_ref()
  let false_val_ref = falseVal.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_select(
    self.get_raw_ref(),
    cond_ref,
    true_val_ref,
    false_val_ref,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => SelectInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Creates a switch terminator with `defaultDest` as its initial successor.
///
/// Add integer case values and their destinations afterward with
/// `SwitchInst::addCase`.
///
/// **Preconditions:** `defaultDest` and the insertion block must belong to the
/// same function, whose current block must not already have a terminator.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `ValueTypeError` when `value` is not an integer, or
/// `UnsetPosition` when the builder is unpositioned.
///
/// **Side effects:** Terminates the current block and initially adds the default
/// CFG edge; later `addCase` calls mutate the switch and its CFG edges.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let void_ty = ctx.getVoidTy()
///   let fty = ctx.getFunctionType(void_ty, [i32_ty])
///
///   let fval = mod.addFunction(fty, "switch_demo")
///   let entry_bb = fval.addBasicBlock(name="entry")
///   let case1_bb = fval.addBasicBlock(name="case1")
///   let default_bb = fval.addBasicBlock(name="default")
///   let value = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(entry_bb)
///   let switch = builder.createSwitch(value, default_bb)
///   let case_val = ctx.getConstInt32(42)
///   switch.addCase(case_val, case1_bb)
///
///   let expect =
///     #|  switch i32 %0, label %default [
///     #|    i32 42, label %case1
///     #|  ]
///
///   inspect(switch, content=expect)
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createSwitch(
  self : Self,
  value : &Value,
  defaultDest : BasicBlock,
  loc~ : SourceLoc,
) -> SwitchInst raise {
  // use `SwitchInst::addCase` to add cases.
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([value, defaultDest])
  guard value.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createSwitch`, value must be an integer type",
      ),
    )
  }
  let value_ref = value.get_raw_value_ref()
  let default_dest_ref = defaultDest.get_raw_ref()
  let res_valueref = @raw.llvm_build_switch(
    self.get_raw_ref(),
    value_ref,
    default_dest_ref,
    0,
  )
  SwitchInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Creates an initially empty PHI node with result type `type_`.
///
/// Add predecessor/value pairs afterward with `PHINode::addIncoming`.
///
/// **Preconditions:** Position the builder before non-PHI instructions in the
/// destination block. Every incoming value must have `type_`, and every incoming
/// block must be a predecessor in the same function.
///
/// **Side effects:** Inserts a PHI node; later `addIncoming` calls mutate it.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let fty = ctx.getFunctionType(i32_ty, [])
///
///   let fval = mod.addFunction(fty, "phi_demo")
///   let entry_bb = fval.addBasicBlock(name="entry")
///   let block_bb = fval.addBasicBlock(name="block")
///   let merge_bb = fval.addBasicBlock(name="merge")
///   let val1 = ctx.getConstInt32(10)
///   let val2 = ctx.getConstInt32(20)
///
///   builder.setInsertPoint(merge_bb)
///   let phi = builder.createPHI(i32_ty, name="result")
///   phi.addIncoming(val1, entry_bb)
///   phi.addIncoming(val2, block_bb)
///
///   inspect(phi, content="  %result = phi i32 [ 10, %entry ], [ 20, %block ]")
/// }
/// ```
pub fn IRBuilder::createPHI(
  self : Self,
  type_ : &Type,
  name~ : String = "",
) -> PHINode raise {
  // use `PHINode::addIncoming` to add incoming values.
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([])
  check_type_context(self.get_context(), type_)
  let type_ref = type_.get_raw_type_ref()
  let res_valueref = @raw.llvm_build_phi(self.get_raw_ref(), type_ref, name) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  PHINode::from_raw(res_valueref, self.get_insert_module())
}

///|
fn format_type_list(types : Array[&Type]) -> String {
  "[" + types.map(ty => ty.to_string()).join(", ") + "]"
}

///|
/// Calls `func` with `args`.
///
/// **Preconditions:** `func`, every argument, and the insertion point must share
/// a Context. For non-variadic functions, argument types must exactly equal all
/// parameter types. For variadic functions, `args` must contain at least all
/// fixed parameters, and those prefix types must match.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `InValidArgument` for a checked parameter mismatch,
/// `UnsetPosition` when unpositioned, or `ContainsNul` for an embedded NUL in
/// `name`.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let add_fty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///   let main_fty = ctx.getFunctionType(i32_ty, [])
///
///   let add_func = mod.addFunction(add_fty, "add")
///   let main_func = mod.addFunction(main_fty, "main")
///   let bb = main_func.addBasicBlock(name="entry")
///   let arg1 = ctx.getConstInt32(10)
///   let arg2 = ctx.getConstInt32(20)
///
///   builder.setInsertPoint(bb)
///   let call = builder.createCall(add_func, [arg1, arg2], name="sum")
///
///   inspect(call, content="  %sum = call i32 @add(i32 10, i32 20)")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createCall(
  self : Self,
  func : Function,
  args : Array[&Value],
  name~ : String = "",
  loc~ : SourceLoc,
) -> CallInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([func])
  self.check_value_owners(args)
  let func_ty = func.getType()
  let param_tys = func_ty.getParamTypes()
  let arg_tys = args.map(v => v.getType())
  if !func_ty.isVarArg() {
    guard param_tys == arg_tys else {
      raise InValidArgument(
        (
          $| loc: \{loc}:
          $| Misuse `IRBuilder::createCall`, arguments must match function parameter types
          $|    param_tys: \{format_type_list(param_tys)}
          $|    arg_tys: \{format_type_list(arg_tys)}
        ),
      )
    }
  } else {
    let param_len = param_tys.length()
    let mut type_mismatch = false
    for i in 0..<param_len {
      if param_tys[i] != arg_tys[i] {
        type_mismatch = true
        break
      }
    }
    guard !type_mismatch else {
      raise InValidArgument(
        (
          $| loc: \{loc}:
          $| Misuse `IRBuilder::createCall`, fixed arguments must match function parameter types
          $|    param_tys: \{format_type_list(param_tys)}
          $|    arg_tys: \{format_type_list(arg_tys)}
        ),
      )
    }
  }
  let func_type_ref = func_ty.get_raw_type_ref()
  let func_ref = func.get_raw_value_ref()
  let args_refs = args.map(v => v.get_raw_value_ref())
  let res_valueref = @raw.llvm_build_call2(
    self.get_raw_ref(),
    func_type_ref,
    func_ref,
    args_refs,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  CallInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Calls `funcPtr` using the explicit signature `funcType`.
///
/// Opaque LLVM pointers do not encode a function signature, so `funcType` is a
/// required caller-supplied contract.
///
/// **Preconditions:** `funcType` must describe the function actually addressed
/// by `funcPtr`; fixed argument types and count must match, and variadic calls
/// must include the fixed prefix. All values, types, and the insertion point must
/// share a Context. This wrapper checks only that `funcPtr` is a pointer.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `ValueTypeError` when `funcPtr` is not a pointer,
/// `UnsetPosition` when unpositioned, or `ContainsNul` for an embedded NUL in
/// `name`.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let func_ty = ctx.getFunctionType(i32_ty, [i32_ty, i32_ty])
///   let func_ptr_ty = ctx.getPtrTy()
///   let main_fty = ctx.getFunctionType(i32_ty, [func_ptr_ty])
///
///   let main_func = mod.addFunction(main_fty, "main")
///   let bb = main_func.addBasicBlock(name="entry")
///   let func_ptr = main_func.getArg(0).unwrap()
///   let arg1 = ctx.getConstInt32(10)
///   let arg2 = ctx.getConstInt32(20)
///
///   builder.setInsertPoint(bb)
///   let call = builder.createCallPtr(
///     func_ptr,
///     func_ty,
///     [arg1, arg2],
///     name="result",
///   )
///
///   inspect(call, content="  %result = call i32 %0(i32 10, i32 20)")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createCallPtr(
  self : Self,
  funcPtr : &Value,
  funcType : FunctionType,
  args : Array[&Value],
  name~ : String = "",
  loc~ : SourceLoc,
) -> CallInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([funcPtr])
  self.check_value_owners(args)
  check_type_context(self.get_context(), funcType)
  guard funcPtr.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createCallPtr`, funcPtr must be a pointer type
      ),
    )
  }
  let func_type_ref = funcType.get_raw_type_ref()
  let func_ptr_ref = funcPtr.get_raw_value_ref()
  let args_refs = args.map(v => v.get_raw_value_ref())
  let res_valueref = @raw.llvm_build_call2(
    self.get_raw_ref(),
    func_type_ref,
    func_ptr_ref,
    args_refs,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  CallInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Emits a call to the inline-assembly value `inlineAsm` with `args`.
///
/// The call signature is obtained from `inlineAsm.getFunctionType()` and
/// validated against the runtime types of `args` before emitting the LLVM call
/// instruction.
///
/// **Parameters:**
///
/// - `inlineAsm`: The inline-assembly callee created with `InlineAsm::get`.
/// - `args`: Operand values matching `inlineAsm.getFunctionType()`'s parameter
///   types.
/// - `name`: Optional SSA result name for non-void inline-assembly calls.
///   Defaults to `""`.
///
/// **Preconditions:** `inlineAsm` and every element of `args` must belong to
/// this builder's `Context` (and to its insertion `Module` where module-owned).
/// Template and constraint syntax are target-dependent and validated by the
/// backend during lowering rather than by this builder method.
///
/// **Errors:** Raises `UnsetPosition` when the builder has no insertion point,
/// `ValueOwnerError` when `inlineAsm` or an argument has a foreign `Context` or
/// `Module`, `InValidArgument` when `args` do not match the inline assembly's
/// parameter types, or `StringError::ContainsNul` when `name` contains an
/// embedded NUL byte.
///
/// **Side effects:** Appends a `CallInst` at the builder's current insertion
/// point.
///
/// **LLVM API:** `LLVMBuildCall2`.
///
/// **See also:** `InlineAsm::get`, `IRBuilder::createCall`,
/// `IRBuilder::createCallPtr`.
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("inline_asm_barrier")
///   let builder = ctx.createBuilder()
///   let ptr_ty = ctx.getPtrTy()
///   let asm_ty = ctx.getFunctionType(ctx.getVoidTy(), [ptr_ty])
///   let barrier = @IR.InlineAsm::get(asm_ty, "", "r,~{memory}", true)
///   let f = mod.addFunction(asm_ty, "barrier")
///   guard f.getArg(0) is Some(slot) else { fail("missing argument") }
///   builder.setInsertPoint(f.addBasicBlock())
///   let call = builder.createInlineAsmCall(barrier, [slot])
///   builder.createRetVoid() |> ignore
///   inspect(
///     call,
///     content="  call void asm sideeffect \"\", \"r,~{memory}\"(ptr %0)",
///   )
///   mod.verify()
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createInlineAsmCall(
  self : Self,
  inlineAsm : InlineAsm,
  args : Array[&Value],
  name~ : String = "",
  loc~ : SourceLoc,
) -> CallInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([inlineAsm])
  self.check_value_owners(args)
  let func_ty = inlineAsm.getFunctionType()
  let param_tys = func_ty.getParamTypes()
  let arg_tys = args.map(v => v.getType())
  if !func_ty.isVarArg() {
    guard param_tys == arg_tys else {
      raise InValidArgument(
        (
          $| loc: \{loc}:
          $| Misuse `IRBuilder::createInlineAsmCall`, arguments must match inline assembly parameter types
          $|    param_tys: \{format_type_list(param_tys)}
          $|    arg_tys: \{format_type_list(arg_tys)}
        ),
      )
    }
  } else {
    let param_len = param_tys.length()
    let mut type_mismatch = arg_tys.length() < param_len
    if !type_mismatch {
      for i in 0..<param_len {
        if param_tys[i] != arg_tys[i] {
          type_mismatch = true
          break
        }
      }
    }
    guard !type_mismatch else {
      raise InValidArgument(
        (
          $| loc: \{loc}:
          $| Misuse `IRBuilder::createInlineAsmCall`, fixed arguments must match inline assembly parameter types
          $|    param_tys: \{format_type_list(param_tys)}
          $|    arg_tys: \{format_type_list(arg_tys)}
        ),
      )
    }
  }
  let res_valueref = @raw.llvm_build_call2(
    self.get_raw_ref(),
    (func_ty : &Type).get_raw_type_ref(),
    inlineAsm.get_raw_value_ref(),
    args.map(v => v.get_raw_value_ref()),
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  CallInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Replaces the immediate aggregate element at `index` with `value`.
///
/// This one-index convenience API addresses a direct struct field or array
/// element, not a nested index path.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `ValueTypeError` unless `aggregate` is a supported
/// aggregate and `value` has the selected element type; raises
/// `InValidArgument` when `index` is out of bounds. It also reports an unset
/// insertion point, an embedded NUL in `name`, or an unsupported folded constant.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let struct_ty = ctx.getStructType([i32_ty, i32_ty])
///   let fty = ctx.getFunctionType(struct_ty, [struct_ty, i32_ty])
///
///   let fval = mod.addFunction(fty, "insertvalue_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let aggregate = fval.getArg(0).unwrap()
///   let new_value = fval.getArg(1).unwrap()
///
///   builder.setInsertPoint(bb)
///   let insert = builder.createInsertValue(
///     aggregate,
///     new_value,
///     1,
///     name="updated",
///   )
///
///   inspect(insert, content="  %updated = insertvalue { i32, i32 } %0, i32 %1, 1")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createInsertValue(
  self : Self,
  aggregate : &Value,
  value : &Value,
  index : Int32,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([aggregate, value])
  guard aggregate.getType().tryAsAggregateType() is Some(aggre_ty) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createInsertValue`, aggregate must be an aggregate type
      ),
    )
  }
  guard aggre_ty.getElementType(index) is Some(aggre_elem_ty) else {
    raise InValidArgument(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createInsertValue`, index out of bounds for aggregate type
      ),
    )
  }
  guard aggre_elem_ty == value.getType() else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createInsertValue`, value type must match the aggregate element type at index
      ),
    )
  }
  let aggregate_ref = aggregate.get_raw_value_ref()
  let value_ref = value.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_insert_value(
    self.get_raw_ref(),
    aggregate_ref,
    value_ref,
    index.reinterpret_as_uint(),
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => InsertValueInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Extracts the immediate aggregate element at `index`.
///
/// This one-index convenience API addresses a direct struct field or array
/// element, not a nested index path.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `ValueTypeError` unless `aggregate` is a supported
/// aggregate; raises `InValidArgument` when `index` is out of bounds. It also
/// reports an unset insertion point, an embedded NUL in `name`, or an unsupported
/// folded constant.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let struct_ty = ctx.getStructType([i32_ty, i32_ty])
///   let fty = ctx.getFunctionType(i32_ty, [struct_ty])
///
///   let fval = mod.addFunction(fty, "extractvalue_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let aggregate = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let extract = builder.createExtractValue(aggregate, 0, name="field")
///
///   inspect(extract, content="  %field = extractvalue { i32, i32 } %0, 0")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createExtractValue(
  self : Self,
  aggregate : &Value,
  index : Int32,
  name~ : String = "",
  loc~ : SourceLoc,
) -> &Value raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([aggregate])
  guard aggregate.getType().tryAsAggregateType() is Some(aggre_ty) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createExtractValue`, aggregate must be an aggregate type",
      ),
    )
  }
  match aggre_ty.asAggregateTypeEnum() {
    StructType(sty) => {
      guard index >= 0 && index < sty.numOfElements() else {
        raise InValidArgument(
          (
            $| loc: \{loc}:
            $| Misuse `IRBuilder::createExtractValue`, index out of bounds for struct type",
          ),
        )
      }
    }
    ArrayType(aty) => {
      guard index >= 0 && index < aty.getElementCount() else {
        raise InValidArgument(
          (
            $| loc: \{loc}:
            $| Misuse `IRBuilder::createExtractValue`, index out of bounds for array type",
          ),
        )
      }
    }
  }
  let aggregate_ref = aggregate.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_extract_value(
    self.get_raw_ref(),
    aggregate_ref,
    index.reinterpret_as_uint(),
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  //ExtractValueInst::from_raw(res_valueref, self.get_insert_module())
  match @raw.llvm_is_constant(res_valueref) {
    true => self.wrap_constant(res_valueref)
    false => ExtractValueInst::from_raw(res_valueref, self.get_insert_module())
  }
}

///|
/// Allocates enough heap storage for one value of `ty` by calling `malloc`.
///
/// **Returns:** A call instruction whose value is the allocated opaque pointer.
/// The runtime may return null when allocation fails.
///
/// **Preconditions:** `ty` must be sized and share the builder's Context. This
/// wrapper rejects abstract types but does not independently reject every
/// unsized composite type.
///
/// **Side effects:** Inserts a `malloc` call and may add or reuse a `malloc`
/// declaration in the current Module. Executing the generated call allocates
/// storage that must eventually be released, normally with `createFree`.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let i32_ty = ctx.getInt32Ty()
///   let ptr_ty = ctx.getPtrTy()
///   let fty = ctx.getFunctionType(ptr_ty, [])
///
///   let fval = mod.addFunction(fty, "malloc_demo")
///   let bb = fval.addBasicBlock(name="entry")
///
///   builder.setInsertPoint(bb)
///   let malloc = builder.createMalloc(i32_ty, name="ptr")
///
///   inspect(
///     malloc,
///     content="  %ptr = tail call ptr @malloc(i32 ptrtoint (ptr getelementptr (i32, ptr null, i32 1) to i32))",
///   )
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createMalloc(
  self : Self,
  ty : &Type,
  name~ : String = "",
  loc~ : SourceLoc,
) -> CallInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([])
  check_type_context(self.get_context(), ty)
  guard !(ty.tryAsAbstractType() is Some(_)) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createMalloc`, ty must not be an abstract type, type is \{ty}
      ),
    )
  }
  let typeref = ty.get_raw_type_ref()
  let res_valueref = @raw.llvm_build_malloc(self.get_raw_ref(), typeref, name) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  CallInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Releases heap storage by calling `free(ptr)`.
///
/// **Preconditions:** `ptr` must be null or a still-live allocation accepted by
/// the target C runtime's `free`; it must not be freed again afterward.
///
/// **Side effects:** Inserts a `free` call and may add or reuse its declaration.
/// Executing the generated call ends the allocation's lifetime.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let void_ty = ctx.getVoidTy()
///   let ptr_ty = ctx.getPtrTy()
///   let fty = ctx.getFunctionType(void_ty, [ptr_ty])
///
///   let fval = mod.addFunction(fty, "free_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let ptr_arg = fval.getArg(0).unwrap()
///
///   builder.setInsertPoint(bb)
///   let free = builder.createFree(ptr_arg)
///
///   inspect(free, content="  tail call void @free(ptr %0)")
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createFree(
  self : Self,
  ptr : &Value,
  loc~ : SourceLoc,
) -> CallInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([ptr])
  guard ptr.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}
        $| Misuse `IRBuilder::createFree`, ptr must be a pointer type",
      ),
    )
  }
  let ptr_ref = ptr.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_free(self.get_raw_ref(), ptr_ref)
  CallInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Copies `size` bytes from `src` to `dst` using LLVM's `memcpy` intrinsic.
///
/// **Parameters:** `dst_align` and `src_align` are byte-alignment promises; each
/// must be zero (unknown) or a power of two. `size` is an integer byte count.
///
/// **Preconditions:** The two memory ranges must be valid for `size` bytes and
/// must not overlap. The stated alignments must hold at runtime. Use
/// `createMemMove` when overlap is possible.
///
/// **Side effects:** Inserts a non-volatile `llvm.memcpy` intrinsic call that
/// writes the destination range when executed.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let void_ty = ctx.getVoidTy()
///   let ptr_ty = ctx.getPtrTy()
///   let i64_ty = ctx.getInt64Ty()
///   let fty = ctx.getFunctionType(void_ty, [ptr_ty, ptr_ty, i64_ty])
///
///   let fval = mod.addFunction(fty, "memcpy_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let dst = fval.getArg(0).unwrap()
///   let src = fval.getArg(1).unwrap()
///   let size = fval.getArg(2).unwrap()
///
///   builder.setInsertPoint(bb)
///   let memcpy = builder.createMemCpy(dst, 4, src, 4, size)
///
///   inspect(
///     memcpy,
///     content="  call void @llvm.memcpy.p0.p0.i64(ptr align 4 %0, ptr align 4 %1, i64 %2, i1 false)",
///   )
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createMemCpy(
  self : Self,
  dst : &Value,
  dst_align : Int32,
  src : &Value,
  src_align : Int32,
  size : &Value,
  loc~ : SourceLoc,
) -> CallInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([dst, src, size])
  guard dst.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createMemcpy`, dst must be a pointer type",
      ),
    )
  }
  guard src.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createMemcpy`, src must be a pointer type",
      ),
    )
  }
  guard size.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createMemcpy`, size must be an integer type",
      ),
    )
  }
  let dst_ref = dst.get_raw_value_ref()
  let dst_align = dst_align.reinterpret_as_uint()
  let src_ref = src.get_raw_value_ref()
  let src_align = src_align.reinterpret_as_uint()
  let size_ref = size.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_mem_cpy(
    self.get_raw_ref(),
    dst_ref,
    dst_align,
    src_ref,
    src_align,
    size_ref,
  )
  CallInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Fills `size` bytes at `dst` with the low byte supplied by `value`.
///
/// **Parameters:** `value` must be `i8`; `size` is an integer byte count; `align`
/// is a byte-alignment promise and must be zero (unknown) or a power of two.
///
/// **Preconditions:** The destination range must be writable for `size` bytes,
/// and its runtime alignment must satisfy `align`. The wrapper checks only that
/// `value` is some integer, so callers must enforce the `i8` requirement.
///
/// **Side effects:** Inserts a non-volatile `llvm.memset` intrinsic call that
/// writes the destination range when executed.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let void_ty = ctx.getVoidTy()
///   let ptr_ty = ctx.getPtrTy()
///   let i8_ty = ctx.getInt8Ty()
///   let i64_ty = ctx.getInt64Ty()
///   let fty = ctx.getFunctionType(void_ty, [ptr_ty, i8_ty, i64_ty])
///
///   let fval = mod.addFunction(fty, "memset_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let dst = fval.getArg(0).unwrap()
///   let value = fval.getArg(1).unwrap()
///   let size = fval.getArg(2).unwrap()
///
///   builder.setInsertPoint(bb)
///   let memset = builder.createMemSet(dst, value, size, 4)
///
///   inspect(
///     memset,
///     content="  call void @llvm.memset.p0.i64(ptr align 4 %0, i8 %1, i64 %2, i1 false)",
///   )
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createMemSet(
  self : Self,
  dst : &Value,
  value : &Value,
  size : &Value,
  align : Int32,
  loc~ : SourceLoc,
) -> CallInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([dst, value, size])
  guard dst.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createMemSet`, dst must be a pointer type",
      ),
    )
  }
  guard value.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createMemSet`, value must be an integer type",
      ),
    )
  }
  guard size.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc: \{loc}:
        $| Misuse `IRBuilder::createMemSet`, size must be an integer type",
      ),
    )
  }
  let dst_ref = dst.get_raw_value_ref()
  let value_ref = value.get_raw_value_ref()
  let size_ref = size.get_raw_value_ref()
  let align = align.reinterpret_as_uint()
  let res_valueref = @raw.llvm_build_mem_set(
    self.get_raw_ref(),
    dst_ref,
    value_ref,
    size_ref,
    align,
  )
  CallInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Copies `size` bytes from `src` to `dst`, permitting overlapping ranges.
///
/// **Parameters:** `dst_align` and `src_align` are byte-alignment promises; each
/// must be zero (unknown) or a power of two. `size` is an integer byte count.
///
/// **Preconditions:** Both memory ranges must be valid for `size` bytes and the
/// stated alignments must hold at runtime. Overlap is allowed.
///
/// **Side effects:** Inserts a non-volatile `llvm.memmove` intrinsic call that
/// writes the destination range when executed.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("demo")
///   let builder = ctx.createBuilder()
///
///   let void_ty = ctx.getVoidTy()
///   let ptr_ty = ctx.getPtrTy()
///   let i64_ty = ctx.getInt64Ty()
///   let fty = ctx.getFunctionType(void_ty, [ptr_ty, ptr_ty, i64_ty])
///
///   let fval = mod.addFunction(fty, "memmove_demo")
///   let bb = fval.addBasicBlock(name="entry")
///   let dst = fval.getArg(0).unwrap()
///   let src = fval.getArg(1).unwrap()
///   let size = fval.getArg(2).unwrap()
///
///   builder.setInsertPoint(bb)
///   let memmove = builder.createMemMove(dst, 4, src, 4, size)
///
///   inspect(
///     memmove,
///     content="  call void @llvm.memmove.p0.p0.i64(ptr align 4 %0, ptr align 4 %1, i64 %2, i1 false)",
///   )
/// }
/// ```
#callsite(autofill(loc))
pub fn IRBuilder::createMemMove(
  self : Self,
  dst : &Value,
  dst_align : Int32,
  src : &Value,
  src_align : Int32,
  size : &Value,
  loc~ : SourceLoc,
) -> CallInst raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([dst, src, size])
  guard dst.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc \{loc}:
        $| Misuse `IRBuilder::createMemMove`, dst must be a pointer type
      ),
    )
  }
  guard src.getType().asTypeEnum() is PointerType(_) else {
    raise ValueTypeError(
      (
        $| loc \{loc}:
        $| Misuse `IRBuilder::createMemMove`, src must be a pointer type
      ),
    )
  }
  guard size.getType().tryAsIntType() is Some(_) else {
    raise ValueTypeError(
      (
        $| loc \{loc}:
        $| Misuse `IRBuilder::createMemMove`, size must be an integer type
      ),
    )
  }
  let dst_ref = dst.get_raw_value_ref()
  let dst_align = dst_align.reinterpret_as_uint()
  let src_ref = src.get_raw_value_ref()
  let src_align = src_align.reinterpret_as_uint()
  let size_ref = size.get_raw_value_ref()
  let res_valueref = @raw.llvm_build_mem_move(
    self.get_raw_ref(),
    dst_ref,
    dst_align,
    src_ref,
    src_align,
    size_ref,
  )
  CallInst::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Adds a private, null-terminated UTF-8 string constant to the current Module.
///
/// **Parameters:** `string` supplies the bytes before the trailing NUL; `name`
/// is an optional LLVM global name. Neither may contain an embedded NUL.
///
/// **Errors:** Raises `ValueOwnerError` when an operand/type has a foreign Context
/// or an operand depends on a different Module.
///
/// Raises `UnsetPosition` when the builder has no current Module, or
/// `ContainsNul` when either string cannot cross the C-string boundary.
///
/// **Side effects:** Creates a new global constant in the Module associated with
/// the insertion point. It does not insert an instruction into the current block.
///
/// **Lifecycle:** The returned wrapper is owned by that Module and becomes
/// invalid when the Module is disposed.
pub fn IRBuilder::createGlobalString(
  self : Self,
  string : String,
  name~ : String = "",
) -> GlobalConstant raise {
  guard self.positioned is Set(_) else { raise UnsetPosition }
  self.check_value_owners([])
  let res_valueref = @raw.llvm_build_global_string(
    self.get_raw_ref(),
    string,
    name,
  ) catch {
    @raw.EmbeddedNul => raise ContainsNul
  }
  GlobalConstant::from_raw(res_valueref, self.get_insert_module())
}

///|
/// Inserts an `unreachable` terminator at the end of the selected block.
///
/// This does not call panic or insert a return. Reaching it is undefined
/// behavior; emit the terminating runtime call separately.
///
/// **Errors:** Raises `BuilderError::UnsetPosition` before positioning, or
/// `BuilderError::InValidInsertPoint` unless positioned at the end of a block
/// without a terminator.
///
/// **Lifecycle:** The returned instruction retains the selected module.
/// Erasing it or its parent invalidates all aliases.
///
/// **Side effects:** Terminates the block. Reposition before inserting more IR.
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = Context::new()
///   let mod = ctx.addModule("never")
///   let fty = ctx.getFunctionType(ctx.getVoidTy(), [])
///   let panic_fn = mod.addFunction(fty, "panic")
///   panic_fn.addFnAttr(NoReturn)
///   let entry = mod.addFunction(fty, "entry").addBasicBlock()
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(entry)
///   builder.createCall(panic_fn, []) |> ignore
///   inspect(builder.createUnreachable(), content="  unreachable")
///   mod.verify()
/// }
/// ```
pub fn IRBuilder::createUnreachable(
  self : Self,
) -> UnreachableInst raise BuilderError {
  let owner_module = self.get_insert_module()
  guard self.at_block_end &&
    self.getInsertBlock() is Some(bb) &&
    bb.getTerminator() is None else {
    raise InValidInsertPoint(
      "unreachable requires the end of an unterminated block",
    )
  }
  UnreachableInst::from_raw(
    @raw.llvm_build_unreachable(self.get_raw_ref()),
    owner_module,
  )
}

// =======================================================
// Debug locations
// =======================================================

///|
/// Sets the debug location attached to instructions created afterwards.
///
/// Passing `None` clears it, like `clearCurrentDebugLocation`. Repositioning
/// the builder does not change the current location.
///
/// **Errors:** Raises `MetadataContextMismatch` when `location` belongs to
/// another context.
///
/// **Preconditions:** The location's scope must belong to the subprogram of
/// the function receiving the instructions. Calls to functions that have a
/// subprogram must carry a location when the caller has one; the verifier
/// rejects such calls without a location.
///
/// **Side effects:** Changes the builder's state only; existing instructions
/// keep their locations. Constant-folded results are not instructions and
/// carry no location.
///
/// **LLVM API:** `LLVMSetCurrentDebugLocation2`.
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("locs")
///   let dib = @IR.DIBuilder::new(mod)
///   let file = dib.createFile("main.runa", "/src")
///   let sp = dib.createFunction(
///     file,
///     "f",
///     "f",
///     file,
///     1,
///     dib.createSubroutineType(file, []),
///   )
///   let builder = ctx.createBuilder()
///   inspect(builder.getCurrentDebugLocation() is None, content="true")
///   let loc = ctx.createDebugLocation(4, 2, sp)
///   builder.setCurrentDebugLocation(Some(loc))
///   inspect(builder.getCurrentDebugLocation() == Some(loc), content="true")
///   builder.clearCurrentDebugLocation()
///   inspect(builder.getCurrentDebugLocation() is None, content="true")
/// }
/// ```
pub fn IRBuilder::setCurrentDebugLocation(
  self : Self,
  location : DILocation?,
) -> Unit raise DebugInfoError {
  let md = match location {
    Some(location) => {
      check_metadata_context(self.get_context(), location.value.context)
      location.value.md
    }
    None => @raw.LLVMMetadataRef::null()
  }
  @raw.llvm_set_current_debug_location2(self.get_raw_ref(), md)
}

///|
/// Returns the debug location attached to newly created instructions, if any.
///
/// **LLVM API:** `LLVMGetCurrentDebugLocation2`.
pub fn IRBuilder::getCurrentDebugLocation(self : Self) -> DILocation? {
  DILocation::from_nullable(
    @raw.llvm_get_current_debug_location2(self.get_raw_ref()),
    self.get_context(),
  )
}

///|
/// Clears the current debug location; later instructions get no location.
///
/// **LLVM API:** `LLVMSetCurrentDebugLocation2` with a null location.
pub fn IRBuilder::clearCurrentDebugLocation(self : Self) -> Unit {
  @raw.llvm_set_current_debug_location2(
    self.get_raw_ref(),
    @raw.LLVMMetadataRef::null(),
  )
}
