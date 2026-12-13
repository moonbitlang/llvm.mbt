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
  ByteSwap
  FPToIntSat
  FloatingPoint(Int32)
}

///|
fn fp_overload_suffix(fp : FPTypeEnum) -> String {
  match fp {
    HalfType(_) => "f16"
    BFloatType(_) => "bf16"
    FloatType(_) => "f32"
    DoubleType(_) => "f64"
    FP128Type(_) => "f128"
  }
}

///|
/// Gets or inserts an integer overflow, integer funnel-shift, integer
/// bit-counting, integer byte-swap, saturating float-to-integer, or scalar
/// floating-point intrinsic declaration.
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
/// - `T (T)` (even-byte integer): `llvm.bswap`.
///   Reverses the byte order of an integer whose bit width is a positive
///   multiple of 16 (`i16`, `i32`, `i64`, `i128`).
/// - `IntTy (FPTy)` (two overloads `[IntTy, FPTy]`): `llvm.fptosi.sat`,
///   `llvm.fptoui.sat`.
///   Converts a scalar floating-point value to a signed (`fptosi.sat`) or
///   unsigned (`fptoui.sat`) scalar integer, saturating out-of-range inputs to
///   the target integer bounds and mapping `NaN` to `0`.
/// - `T (T)`: `llvm.fabs`, `llvm.sqrt`, `llvm.floor`, `llvm.ceil`, `llvm.trunc`,
///   `llvm.round`, `llvm.roundeven`, `llvm.rint`, `llvm.nearbyint`.
/// - `T (T, T)`: `llvm.copysign`, `llvm.minnum`, `llvm.maxnum`, `llvm.minimum`,
///   `llvm.maximum`.
/// - `T (T, T, T)` (floating-point): `llvm.fma`, `llvm.fmuladd`.
///
/// For single-overload families, `overloadTypes` must contain exactly one
/// scalar type from this module's context: an integer for overflow,
/// funnel-shift, and bit-counting intrinsics; an integer whose bit width is a
/// positive multiple of 16 (`i16`, `i32`, `i64`, `i128`) for `llvm.bswap`; or
/// `half`, `bfloat`, `float`, `double`, or `fp128` for floating-point
/// intrinsics. For `llvm.fptosi.sat` and `llvm.fptoui.sat`, `overloadTypes`
/// must contain exactly two scalar types `[IntTy, FPTy]` from this module's
/// context: a scalar integer result type followed by a scalar floating-point
/// operand type. Vectors are not supported. Floating-point declarations use
/// LLVM overload suffixes such as `f32` and `f64`; target support for executing
/// each floating-point type varies.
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
///   let mod = ctx.addModule("bswap_and_sat")
///   let i32_ty = ctx.getInt32Ty()
///   let f64_ty = ctx.getDoubleTy()
///   let bswap = mod.getIntrinsicDeclaration("llvm.bswap", [i32_ty])
///   let sat = mod.getIntrinsicDeclaration("llvm.fptosi.sat", [i32_ty, f64_ty])
///   inspect(bswap.getValueName() == Some("llvm.bswap.i32"), content="true")
///   inspect(sat.getValueName() == Some("llvm.fptosi.sat.i32.f64"), content="true")
///   let f = mod.addFunction(ctx.getFunctionType(i32_ty, [f64_ty]), "conv_swap")
///   guard f.getArg(0) is Some(val) else { fail("missing argument") }
///   let builder = ctx.createBuilder()
///   builder.setInsertPoint(f.addBasicBlock())
///   let clamped = builder.createCall(sat, [val])
///   builder.createRet(builder.createCall(bswap, [clamped])) |> ignore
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
    "llvm.bswap" => ByteSwap
    "llvm.fptosi.sat" | "llvm.fptoui.sat" => FPToIntSat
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
  let ctx = self.getContext()
  let (suffix, expected, raw_overload_types) = match family {
    FPToIntSat => {
      guard overloadTypes is [int_ty, fp_ty] else {
        raise InValidTypeError(
          "Saturating float-to-integer intrinsics require exactly two overload types: a scalar integer result type and a scalar floating-point operand type",
        )
      }
      guard int_ty.getContext() == ctx &&
        fp_ty.getContext() == ctx &&
        int_ty.tryAsIntTypeEnum() is Some(_) &&
        fp_ty.tryAsFPTypeEnum() is Some(fp) else {
        raise InValidTypeError(
          "Saturating float-to-integer intrinsic types must be a scalar integer result type followed by a scalar floating-point operand type from the module context",
        )
      }
      (
        int_ty.to_string() + "." + fp_overload_suffix(fp),
        ctx.getFunctionType(int_ty, [fp_ty]),
        [int_ty.get_raw_type_ref(), fp_ty.get_raw_type_ref()],
      )
    }
    _ => {
      guard overloadTypes is [ty] else {
        raise InValidTypeError(
          match family {
            IntegerOverflow =>
              "Overflow intrinsics require exactly one scalar integer overload type"
            FunnelShift =>
              "Funnel shift intrinsics require exactly one scalar integer overload type"
            BitCountZeros | BitCountPop =>
              "Bit-counting intrinsics require exactly one scalar integer overload type"
            ByteSwap =>
              "Byte-swap intrinsics require exactly one scalar integer overload type"
            FloatingPoint(_) =>
              "Floating-point intrinsics require exactly one scalar floating-point overload type"
            FPToIntSat => panic()
          },
        )
      }
      match family {
        IntegerOverflow => {
          guard ty.getContext() == ctx && ty.tryAsIntTypeEnum() is Some(_) else {
            raise InValidTypeError(
              "Overflow intrinsic type must be a scalar integer from the module context",
            )
          }
          (
            ty.to_string(),
            ctx.getFunctionType(ctx.getStructType([ty, ctx.getInt1Ty()]), [
              ty, ty,
            ]),
            [ty.get_raw_type_ref()],
          )
        }
        FunnelShift => {
          guard ty.getContext() == ctx && ty.tryAsIntTypeEnum() is Some(_) else {
            raise InValidTypeError(
              "Funnel shift intrinsic type must be a scalar integer from the module context",
            )
          }
          (
            ty.to_string(),
            ctx.getFunctionType(ty, [ty, ty, ty]),
            [ty.get_raw_type_ref()],
          )
        }
        BitCountZeros => {
          guard ty.getContext() == ctx && ty.tryAsIntTypeEnum() is Some(_) else {
            raise InValidTypeError(
              "Bit-counting intrinsic type must be a scalar integer from the module context",
            )
          }
          (
            ty.to_string(),
            ctx.getFunctionType(ty, [ty, ctx.getInt1Ty()]),
            [ty.get_raw_type_ref()],
          )
        }
        BitCountPop => {
          guard ty.getContext() == ctx && ty.tryAsIntTypeEnum() is Some(_) else {
            raise InValidTypeError(
              "Bit-counting intrinsic type must be a scalar integer from the module context",
            )
          }
          (
            ty.to_string(),
            ctx.getFunctionType(ty, [ty]),
            [ty.get_raw_type_ref()],
          )
        }
        ByteSwap => {
          guard ty.getContext() == ctx &&
            ty.tryAsIntTypeEnum() is Some(int_ty) &&
            int_ty.getBitWidth() >= 16U &&
            int_ty.getBitWidth() % 16U == 0U else {
            raise InValidTypeError(
              "Byte-swap intrinsic type must be a scalar integer whose bit width is a positive multiple of 16 from the module context",
            )
          }
          (
            ty.to_string(),
            ctx.getFunctionType(ty, [ty]),
            [ty.get_raw_type_ref()],
          )
        }
        FloatingPoint(arity) => {
          guard ty.getContext() == ctx && ty.tryAsFPTypeEnum() is Some(fp) else {
            raise InValidTypeError(
              "Floating-point intrinsic type must be a scalar floating-point type from the module context",
            )
          }
          (
            fp_overload_suffix(fp),
            ctx.getFunctionType(ty, Array::make(arity, ty)),
            [ty.get_raw_type_ref()],
          )
        }
        FPToIntSat => panic()
      }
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
    @raw.llvm_get_intrinsic_declaration(
      self.get_raw_ref(),
      id,
      raw_overload_types,
    ),
    self,
  )
}
