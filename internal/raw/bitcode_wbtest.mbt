///|
test "raw bitcode parse and link helpers handle valid and invalid inputs cleanly" {
  let ctx = llvm_context_create()
  let src = llvm_module_create_with_name_in_context("raw_src", ctx)
  let i32_ty = llvm_int32_type_in_context(ctx)
  let fty = llvm_function_type(i32_ty, [], false)
  let func = llvm_add_function(src, "raw_fn", fty)
  let bb = llvm_append_basic_block_in_context(ctx, func, "entry")
  let builder = llvm_create_builder_in_context(ctx)
  llvm_position_builder_at_end(builder, bb)
  llvm_build_ret(builder, llvm_const_int(i32_ty, 5UL, false)) |> ignore
  llvm_dispose_builder(builder)

  let bitcode = llvm_write_bitcode_to_bytes(src)
  let (parsed, parse_msg, parse_failed) = llvm_parse_bitcode_from_bytes(
    ctx, bitcode,
  )
  assert_false(parse_failed)
  assert_true(parse_msg.is_empty())
  assert_false(parsed.is_null())
  llvm_dispose_module(parsed)

  // Invalid bitcode returns null module and non-empty diagnostic.
  let (bad_mod, bad_msg, bad_failed) = llvm_parse_bitcode_from_bytes(
    ctx, b"corrupt",
  )
  assert_true(bad_failed)
  assert_true(bad_mod.is_null())
  assert_false(bad_msg.is_empty())

  // Zero-clone link from bytes succeeds into empty destination.
  let dest = llvm_module_create_with_name_in_context("raw_dest", ctx)
  let (link_msg, link_status) = llvm_link_bitcode_from_bytes(dest, bitcode)
  assert_eq(link_status, 0)
  assert_true(link_msg.is_empty())

  // Duplicate strong link via clone fails with diagnostic and keeps `src` valid.
  let (dup_msg, dup_failed) = llvm_link_module_clone(dest, src)
  assert_true(dup_failed)
  assert_false(dup_msg.is_empty())
  let (verify_failed, _) = llvm_verify_module(src)
  assert_false(verify_failed)

  llvm_dispose_module(dest)
  llvm_dispose_module(src)
  llvm_context_dispose(ctx)
}
