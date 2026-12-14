// =======================================================
// Linker.h
// =======================================================

///|
/// Links the source module into the destination module.
/// 
/// Links the source module into the destination module. The source 
/// module is destroyed.
/// The return value is true if an error occurred, false otherwise.
/// Use the diagnostic handler to get any diagnostic message.
pub fn llvm_link_modules(dest : LLVMModuleRef, src : LLVMModuleRef) -> Bool {
  __llvm_link_modules2(dest, src).to_moonbit_bool()
}

///|
extern "C" fn __llvm_link_modules2(
  dest : LLVMModuleRef,
  src : LLVMModuleRef,
) -> LLVMBool = "LLVMLinkModules2"

///|
#borrow(path, out_status)
extern "C" fn __llvm_link_bitcode_from_file(
  dest : LLVMModuleRef,
  path : Utf8Z,
  out_status : Ref[Int32],
) -> Bytes = "llvm_mbt_link_bitcode_from_file"

///|
/// Reads and parses a bitcode file into `dest`'s context, then links it
/// directly into `dest` without cloning.
///
/// Returns `(diagnostic, status)` where `status` is `0` on success, `1` on file
/// read failure, `2` on bitcode parse failure, and `3` on link failure.
pub fn llvm_link_bitcode_from_file(
  dest : LLVMModuleRef,
  path : String,
) -> (String, Int32) raise CStringError {
  let path = Utf8Z::from_string(path)
  let out_status = Ref(0)
  let message = __llvm_link_bitcode_from_file(dest, path, out_status)
  (@utf8.decode_lossy(message), out_status.val)
}

///|
#borrow(bitcode, out_status)
extern "C" fn __llvm_link_bitcode_from_bytes(
  dest : LLVMModuleRef,
  bitcode : Bytes,
  out_status : Ref[Int32],
) -> Bytes = "llvm_mbt_link_bitcode_from_bytes"

///|
/// Parses an in-memory bitcode buffer into `dest`'s context, then links it
/// directly into `dest` without cloning.
///
/// Returns `(diagnostic, status)` where `status` is `0` on success, `2` on
/// bitcode parse failure, and `3` on link failure.
pub fn llvm_link_bitcode_from_bytes(
  dest : LLVMModuleRef,
  bitcode : Bytes,
) -> (String, Int32) {
  let out_status = Ref(0)
  let message = __llvm_link_bitcode_from_bytes(dest, bitcode, out_status)
  (@utf8.decode_lossy(message), out_status.val)
}

///|
#borrow(out_failed)
extern "C" fn __llvm_link_module_clone(
  dest : LLVMModuleRef,
  src : LLVMModuleRef,
  out_failed : Ref[LLVMBool],
) -> Bytes = "llvm_mbt_link_module_clone"

///|
/// Clones `src` and links the transient clone into `dest`, leaving `src`
/// intact on both success and failure.
///
/// Both modules must belong to the same `LLVMContextRef`. Returns
/// `(diagnostic, failed)`.
pub fn llvm_link_module_clone(
  dest : LLVMModuleRef,
  src : LLVMModuleRef,
) -> (String, Bool) {
  let out_failed = Ref(to_llvm_bool(false))
  let message = __llvm_link_module_clone(dest, src, out_failed)
  (@utf8.decode_lossy(message), out_failed.val.to_moonbit_bool())
}
