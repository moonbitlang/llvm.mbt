///|
/// Reports an unavailable intrinsic name or a declaration-name collision.
pub suberror IntrinsicError {
  /// LLVM does not recognize this intrinsic base name.
  UnknownName(String)
  /// LLVM recognizes this name, but this wrapper does not yet validate its overloads.
  UnsupportedName(String)
  /// The module already contains an symbol incompatible with an intrinsic declaration at the overload name.
  ConflictingDeclaration(String)
}

///|
priv enum IntrinsicFamily {
  IntegerOverflow
  FunnelShift
  BitCountZeros
  BitCountPop
  FloatingPoint(Int32)
}

///|
/// Gets or inserts an integer overflow, integer funnel-shift, integer
/// bit-counting, or scalar floating-point intrinsic declaration.
///
/// **Parameters:** `name` must be an unsuffixed base name from these families:
///
/// - `{ T, i1 } (T, T)`: `llvm.sadd.with.overflow`, `llvm.ssub.with.overflow`,
///   `llvm.smul.with.overflow`, `llvm.uadd.with.overflow`,
///   `llvm.usub.with.overflow`, `llvm.umul.with.overflow`.
///   The result contains the wrapped arithmetic result and an overflow flag.
///   The `s` variants check the signed range; the `u` variants check the unsigned
///   range, including underflow for subtraction.
/// - `T (T, T, T)` (integer): `llvm.fshl`, `llvm.fshr`.
///   Concatenates the first two integer operands and shifts left (`fshl`) or
///   right (`fshr`) by the third operand modulo the bit width of `T`. Passing
///   the same value for the first two operands performs a bitwise rotate.
/// - `T (T, i1)` (integer): `llvm.cttz`, `llvm.ctlz`.
///   Counts trailing (`cttz`) or leading (`ctlz`) zero bits in the first
///   operand. The second operand (`is_zero_poison`) must be a constant `i1`
///   (`immarg`): when `false`, a zero input returns the bit width of `T`; when
///   `true`, a zero input yields `poison`.
/// - `T (T)` (integer): `llvm.ctpop`.
///   Counts the number of set (`1`) bits in the operand.
/// - `T (T)`: `llvm.fabs`, `llvm.sqrt`, `llvm.floor`, `llvm.ceil`, `llvm.trunc`,
///   `llvm.round`, `llvm.roundeven`, `llvm.rint`, `llvm.nearbyint`.
/// - `T (T, T)`: `llvm.copysign`, `llvm.minnum`, `llvm.maxnum`, `llvm.minimum`,
///   `llvm.maximum`.
/// - `T (T, T, T)` (floating-point): `llvm.fma`, `llvm.fmuladd`.
///
/// `overloadTypes` must contain exactly one scalar type from this module's
/// context: an integer for overflow, funnel-shift, and bit-counting intrinsics,
/// or `half`, `bfloat`, `float`, `double`, or `fp128` for floating-point
/// intrinsics. Vectors are not supported. Floating-point declarations use LLVM
/// overload suffixes such as `f32` and `f64`; target support for executing each
/// floating-point type varies.
///
/// **Errors:** Raises `IntrinsicError::UnknownName` for an unrecognized name,
/// `IntrinsicError::UnsupportedName` for other recognized intrinsics,
/// `InValidTypeError` for an incorrect overload count/type/context, and
/// `IntrinsicError::ConflictingDeclaration` for an incompatible existing symbol or intrinsic definition.
///
/// **Lifecycle:** Returns a module-anchored function. Repeated requests reuse
/// the same declaration. Erasing the function invalidates its aliases.
///
/// **Side effects:** Adds the declaration on its first request.
///
/// **Examples:**
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("overflow")
///   let intrinsic = mod.getIntrinsicDeclaration("llvm.sadd.with.overflow", [
///     ctx.getInt32Ty(),
///   ])
///   inspect(
///     intrinsic.getValueName() == Some("llvm.sadd.with.overflow.i32"),
///     content="true",
///   )
///   mod.verify()
/// }
/// ```
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("rotate")
///   let i32_ty = ctx.getInt32Ty()
///   let fshl = mod.getIntrinsicDeclaration("llvm.fshl", [i32_ty])
///   inspect(fshl.getValueName() == Some("llvm.fshl.i32"), content="true")
///   let rotl = mod.addFunction(
///     ctx.getFunctionType(i32_ty, [i32_ty, i32_ty]),
///     "rotl32",
///   )
///   guard rotl.getArg(0) is Some(val) && rotl.getArg(1) is Some(amt) else {
///     fail("missing arguments")
///   }
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(rotl.addBasicBlock())
///   builder.createRet(builder.createCall(fshl, [val, val, amt])) |> ignore
///   mod.verify()
/// }
/// ```
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("bit_count")
///   let i32_ty = ctx.getInt32Ty()
///   let cttz = mod.getIntrinsicDeclaration("llvm.cttz", [i32_ty])
///   let ctpop = mod.getIntrinsicDeclaration("llvm.ctpop", [i32_ty])
///   inspect(cttz.getValueName() == Some("llvm.cttz.i32"), content="true")
///   inspect(ctpop.getValueName() == Some("llvm.ctpop.i32"), content="true")
///   let f = mod.addFunction(ctx.getFunctionType(i32_ty, [i32_ty]), "bits32")
///   guard f.getArg(0) is Some(val) else { fail("missing argument") }
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(f.addBasicBlock())
///   let tz = builder.createCall(cttz, [val, ctx.getConstFalse()])
///   let pop = builder.createCall(ctpop, [val])
///   builder.createRet(builder.createAdd(tz, pop)) |> ignore
///   mod.verify()
/// }
/// ```
///
/// ```mbt check
/// test {
///   let ctx = @IR.Context::new()
///   let mod = ctx.addModule("sqrt")
///   let sqrt = mod.getIntrinsicDeclaration("llvm.sqrt", [ctx.getDoubleTy()])
///   inspect(sqrt.getValueName() == Some("llvm.sqrt.f64"), content="true")
///   let caller = mod.addFunction(
///     ctx.getFunctionType(ctx.getDoubleTy(), []),
///     "root",
///   )
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(caller.addBasicBlock())
///   builder.createRet(builder.createCall(sqrt, [ctx.getConstDouble(4.0)]))
///   |> ignore
///   mod.verify()
/// }
/// ```
pub fn Module::getIntrinsicDeclaration(
  self : Self,
  name : String,
  overloadTypes : Array[&Type],
) -> Function raise {
  let id = @raw.llvm_lookup_intrinsic_id(name)
  guard id != 0 else { raise UnknownName(name) }
  let family = match name {
    "llvm.sadd.with.overflow"
    | "llvm.ssub.with.overflow"
    | "llvm.smul.with.overflow"
    | "llvm.uadd.with.overflow"
    | "llvm.usub.with.overflow"
    | "llvm.umul.with.overflow" => IntegerOverflow
    "llvm.fshl" | "llvm.fshr" => FunnelShift
    "llvm.cttz" | "llvm.ctlz" => BitCountZeros
    "llvm.ctpop" => BitCountPop
    "llvm.fabs"
    | "llvm.sqrt"
    | "llvm.floor"
    | "llvm.ceil"
    | "llvm.trunc"
    | "llvm.round"
    | "llvm.roundeven"
    | "llvm.rint"
    | "llvm.nearbyint" => FloatingPoint(1)
    "llvm.copysign"
    | "llvm.minnum"
    | "llvm.maxnum"
    | "llvm.minimum"
    | "llvm.maximum" => FloatingPoint(2)
    "llvm.fma" | "llvm.fmuladd" => FloatingPoint(3)
    _ => raise UnsupportedName(name)
  }
  guard overloadTypes is [ty] else {
    raise InValidTypeError(
      match family {
        IntegerOverflow =>
          "Overflow intrinsics require exactly one scalar integer overload type"
        FunnelShift =>
          "Funnel shift intrinsics require exactly one scalar integer overload type"
        BitCountZeros | BitCountPop =>
          "Bit-counting intrinsics require exactly one scalar integer overload type"
        FloatingPoint(_) =>
          "Floating-point intrinsics require exactly one scalar floating-point overload type"
      },
    )
  }
  let ctx = self.getContext()
  let (suffix, expected) = match family {
    IntegerOverflow => {
      guard ty.getContext() == ctx && ty.tryAsIntTypeEnum() is Some(_) else {
        raise InValidTypeError(
          "Overflow intrinsic type must be a scalar integer from the module context",
        )
      }
      (
        ty.to_string(),
        ctx.getFunctionType(ctx.getStructType([ty, ctx.getInt1Ty()]), [ty, ty]),
      )
    }
    FunnelShift => {
      guard ty.getContext() == ctx && ty.tryAsIntTypeEnum() is Some(_) else {
        raise InValidTypeError(
          "Funnel shift intrinsic type must be a scalar integer from the module context",
        )
      }
      (ty.to_string(), ctx.getFunctionType(ty, [ty, ty, ty]))
    }
    BitCountZeros => {
      guard ty.getContext() == ctx && ty.tryAsIntTypeEnum() is Some(_) else {
        raise InValidTypeError(
          "Bit-counting intrinsic type must be a scalar integer from the module context",
        )
      }
      (ty.to_string(), ctx.getFunctionType(ty, [ty, ctx.getInt1Ty()]))
    }
    BitCountPop => {
      guard ty.getContext() == ctx && ty.tryAsIntTypeEnum() is Some(_) else {
        raise InValidTypeError(
          "Bit-counting intrinsic type must be a scalar integer from the module context",
        )
      }
      (ty.to_string(), ctx.getFunctionType(ty, [ty]))
    }
    FloatingPoint(arity) => {
      guard ty.getContext() == ctx && ty.tryAsFPTypeEnum() is Some(fp) else {
        raise InValidTypeError(
          "Floating-point intrinsic type must be a scalar floating-point type from the module context",
        )
      }
      let suffix = match fp {
        HalfType(_) => "f16"
        BFloatType(_) => "bf16"
        FloatType(_) => "f32"
        DoubleType(_) => "f64"
        FP128Type(_) => "f128"
      }
      (suffix, ctx.getFunctionType(ty, Array::make(arity, ty)))
    }
  }
  let overload_name = name + "." + suffix
  if self.getFunction(overload_name) is Some(existing) {
    guard existing.getType() == expected && existing.getNumBasicBlocks() == 0 else {
      raise ConflictingDeclaration(overload_name)
    }
  }
  guard @raw.llvm_get_named_global(self.get_raw_ref(), overload_name).is_null() &&
    @raw.llvm_get_named_global_alias(self.get_raw_ref(), overload_name).is_null() &&
    @raw.llvm_get_named_global_ifunc(self.get_raw_ref(), overload_name).is_null() else {
    raise ConflictingDeclaration(overload_name)
  }
  Function::from_raw(
    @raw.llvm_get_intrinsic_declaration(self.get_raw_ref(), id, [
      ty.get_raw_type_ref(),
    ]),
    self,
  )
}
