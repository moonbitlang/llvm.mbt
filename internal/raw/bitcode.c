/*
 * Bitcode serialization, deserialization, and module-linking adapters for
 * internal/raw/BitWriter.mbt, internal/raw/BitReader.mbt, and
 * internal/raw/Linker.mbt.
 *
 * These helpers manage native LLVM memory buffers, scoped diagnostic-handler
 * capture on LLVMContextRef, and LLVMLinkModules2 source-module consumption so
 * MoonBit callers observe independent Bytes diagnostics and never leak or
 * double-free native handles or MoonBit RC objects.
 */

#include <llvm-c/BitReader.h>
#include <llvm-c/BitWriter.h>
#include <llvm-c/Core.h>
#include <llvm-c/Linker.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef memcpy
#undef memcpy
#endif
#include "moonbit.h"

/* Status codes shared with internal/raw/BitReader.mbt and Linker.mbt. */
enum {
  LLVM_MBT_BITCODE_OK = 0,
  LLVM_MBT_BITCODE_READ_FAILED = 1,
  LLVM_MBT_BITCODE_PARSE_FAILED = 2,
  LLVM_MBT_BITCODE_LINK_FAILED = 3,
};

static moonbit_bytes_t llvm_mbt_bitcode_copy_bytes(const char *data,
                                                   size_t length) {
  if (length > (size_t)INT32_MAX) {
    fputs("LLVM bitcode or diagnostic is too large for MoonBit Bytes\n",
          stderr);
    abort();
  }
  moonbit_bytes_t result = moonbit_make_bytes((int32_t)length, 0);
  if (length != 0) {
    memcpy(result, data, length);
  }
  return result;
}

static moonbit_bytes_t llvm_mbt_bitcode_copy_z(const char *text) {
  if (text == NULL) {
    return moonbit_make_bytes(0, 0);
  }
  return llvm_mbt_bitcode_copy_bytes(text, strlen(text));
}

/* Copy an LLVM-owned message into MoonBit Bytes and dispose it once. */
static moonbit_bytes_t llvm_mbt_bitcode_copy_and_dispose_message(
    char *message) {
  if (message == NULL) {
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t result = llvm_mbt_bitcode_copy_z(message);
  LLVMDisposeMessage(message);
  return result;
}

struct llvm_mbt_diag_capture {
  char *message;
  size_t length;
  size_t capacity;
};

struct llvm_mbt_diag_scope {
  LLVMContextRef context;
  LLVMDiagnosticHandler prev_handler;
  void *prev_ctx;
  struct llvm_mbt_diag_capture capture;
};

static void llvm_mbt_diag_capture_append(struct llvm_mbt_diag_capture *cap,
                                         const char *text) {
  if (text == NULL) {
    return;
  }
  size_t add_len = strlen(text);
  if (add_len == 0) {
    return;
  }
  size_t sep_len = cap->length > 0 ? 1 : 0;
  if (add_len > SIZE_MAX - cap->length - sep_len - 1) {
    fputs("LLVM diagnostic buffer size overflow\n", stderr);
    abort();
  }
  size_t needed = cap->length + sep_len + add_len + 1;
  if (needed > cap->capacity) {
    size_t new_capacity = cap->capacity > 0 ? cap->capacity : 256;
    while (new_capacity < needed) {
      if (new_capacity > SIZE_MAX / 2) {
        new_capacity = needed;
        break;
      }
      new_capacity *= 2;
    }
    char *grown = (char *)realloc(cap->message, new_capacity);
    if (grown == NULL) {
      fputs("Out of memory while capturing LLVM diagnostic\n", stderr);
      abort();
    }
    cap->message = grown;
    cap->capacity = new_capacity;
  }
  if (sep_len != 0) {
    cap->message[cap->length] = '\n';
  }
  memcpy(cap->message + cap->length + sep_len, text, add_len);
  cap->length += sep_len + add_len;
  cap->message[cap->length] = '\0';
}

/*
 * Captures LLVMDSError descriptions during a single parse or link call.
 * LLVMGetDiagInfoDescription allocates a message owned by this callback, so it
 * is always disposed via LLVMDisposeMessage before returning.
 */
static void llvm_mbt_diag_handler(LLVMDiagnosticInfoRef di, void *ctx) {
  if (LLVMGetDiagInfoSeverity(di) != LLVMDSError) {
    return;
  }
  struct llvm_mbt_diag_capture *cap = (struct llvm_mbt_diag_capture *)ctx;
  char *desc = LLVMGetDiagInfoDescription(di);
  if (desc != NULL) {
    llvm_mbt_diag_capture_append(cap, desc);
    LLVMDisposeMessage(desc);
  }
}

static void llvm_mbt_diag_scope_begin(struct llvm_mbt_diag_scope *scope,
                                      LLVMContextRef context) {
  scope->context = context;
  scope->prev_handler = LLVMContextGetDiagnosticHandler(context);
  scope->prev_ctx = LLVMContextGetDiagnosticContext(context);
  scope->capture.message = NULL;
  scope->capture.length = 0;
  scope->capture.capacity = 0;
  LLVMContextSetDiagnosticHandler(context, llvm_mbt_diag_handler,
                                  &scope->capture);
}

static void llvm_mbt_diag_scope_end(struct llvm_mbt_diag_scope *scope) {
  LLVMContextSetDiagnosticHandler(scope->context, scope->prev_handler,
                                  scope->prev_ctx);
}

static void llvm_mbt_diag_scope_free(struct llvm_mbt_diag_scope *scope) {
  free(scope->capture.message);
  scope->capture.message = NULL;
  scope->capture.length = 0;
  scope->capture.capacity = 0;
}

static moonbit_bytes_t llvm_mbt_diag_scope_take_error(
    struct llvm_mbt_diag_scope *scope, const char *fallback) {
  moonbit_bytes_t result;
  if (scope->capture.length > 0) {
    result = llvm_mbt_bitcode_copy_bytes(scope->capture.message,
                                         scope->capture.length);
  } else {
    result = llvm_mbt_bitcode_copy_z(fallback);
  }
  llvm_mbt_diag_scope_free(scope);
  return result;
}

/*
 * Parses `buffer` into `context`, always disposing `buffer` before returning.
 * Returns NULL on success (setting `*out_module` and `*out_failed = 0`), or
 * owned diagnostic MoonBit Bytes on failure (disposing any partial module,
 * setting `*out_module = NULL`, and setting `*out_failed = 1`).
 */
static moonbit_bytes_t llvm_mbt_parse_bitcode_buffer_impl(
    LLVMContextRef context, LLVMMemoryBufferRef buffer,
    LLVMModuleRef *out_module, LLVMBool *out_failed) {
  *out_module = NULL;
  struct llvm_mbt_diag_scope scope;
  llvm_mbt_diag_scope_begin(&scope, context);

  LLVMModuleRef parsed = NULL;
  LLVMBool parse_failed =
      LLVMParseBitcodeInContext2(context, buffer, &parsed);

  llvm_mbt_diag_scope_end(&scope);
  LLVMDisposeMemoryBuffer(buffer);

  if (parse_failed || parsed == NULL) {
    if (parsed != NULL) {
      LLVMDisposeModule(parsed);
    }
    *out_failed = 1;
    return llvm_mbt_diag_scope_take_error(&scope,
                                          "LLVM failed to parse bitcode");
  }

  llvm_mbt_diag_scope_free(&scope);
  *out_module = parsed;
  *out_failed = 0;
  return NULL;
}

/*
 * Reads and parses `path` into `context`. Returns NULL on success (`*out_status
 * == LLVM_MBT_BITCODE_OK`), or owned diagnostic MoonBit Bytes on failure.
 */
static moonbit_bytes_t llvm_mbt_parse_bitcode_file_impl(
    LLVMContextRef context, const char *path, LLVMModuleRef *out_module,
    int32_t *out_status) {
  *out_module = NULL;
  LLVMMemoryBufferRef buffer = NULL;
  char *err_msg = NULL;
  if (LLVMCreateMemoryBufferWithContentsOfFile(path, &buffer, &err_msg) != 0 ||
      buffer == NULL) {
    if (buffer != NULL) {
      LLVMDisposeMemoryBuffer(buffer);
    }
    *out_status = LLVM_MBT_BITCODE_READ_FAILED;
    if (err_msg != NULL) {
      return llvm_mbt_bitcode_copy_and_dispose_message(err_msg);
    }
    return llvm_mbt_bitcode_copy_z("LLVM failed to read bitcode file");
  }
  if (err_msg != NULL) {
    LLVMDisposeMessage(err_msg);
  }

  LLVMBool parse_failed = 0;
  moonbit_bytes_t err = llvm_mbt_parse_bitcode_buffer_impl(
      context, buffer, out_module, &parse_failed);
  *out_status =
      parse_failed ? LLVM_MBT_BITCODE_PARSE_FAILED : LLVM_MBT_BITCODE_OK;
  return err;
}

/*
 * Copies `bitcode` into a temporary LLVM memory buffer and parses it into
 * `context`. Returns NULL on success, or owned diagnostic MoonBit Bytes on
 * failure.
 */
static moonbit_bytes_t llvm_mbt_parse_bitcode_bytes_impl(
    LLVMContextRef context, moonbit_bytes_t bitcode, LLVMModuleRef *out_module,
    LLVMBool *out_failed) {
  *out_module = NULL;
  size_t length = (size_t)Moonbit_array_length(bitcode);
  LLVMMemoryBufferRef buffer = LLVMCreateMemoryBufferWithMemoryRangeCopy(
      (const char *)bitcode, length, "<bitcode>");
  if (buffer == NULL) {
    *out_failed = 1;
    return llvm_mbt_bitcode_copy_z(
        "LLVMCreateMemoryBufferWithMemoryRangeCopy returned NULL");
  }
  return llvm_mbt_parse_bitcode_buffer_impl(context, buffer, out_module,
                                            out_failed);
}

/*
 * Links owned `src` into `dest` under scoped diagnostic capture on `dest`'s
 * context. LLVMLinkModules2 unconditionally destroys `src` on both success and
 * failure, so the caller must never dispose `src` afterward.
 * Returns NULL on success, or owned diagnostic MoonBit Bytes on failure.
 */
static moonbit_bytes_t llvm_mbt_link_owned_module_impl(
    LLVMModuleRef dest, LLVMModuleRef src, LLVMBool *out_failed) {
  LLVMContextRef context = LLVMGetModuleContext(dest);
  struct llvm_mbt_diag_scope scope;
  llvm_mbt_diag_scope_begin(&scope, context);

  LLVMBool link_failed = LLVMLinkModules2(dest, src);

  llvm_mbt_diag_scope_end(&scope);

  if (link_failed) {
    *out_failed = 1;
    return llvm_mbt_diag_scope_take_error(&scope,
                                          "LLVM failed to link modules");
  }

  llvm_mbt_diag_scope_free(&scope);
  *out_failed = 0;
  return NULL;
}

/*
 * MoonBit extern: llvm_write_bitcode_to_bytes (internal/raw/BitWriter.mbt).
 * `module` is borrowed for this call. LLVMWriteBitcodeToMemoryBuffer returns an
 * owned buffer; this function copies its exact bytes and disposes it before
 * returning, so the MoonBit result has no native lifetime dependency.
 */
moonbit_bytes_t llvm_mbt_write_bitcode_to_bytes(LLVMModuleRef module) {
  LLVMMemoryBufferRef buffer = LLVMWriteBitcodeToMemoryBuffer(module);
  if (buffer == NULL) {
    fputs("LLVM returned a null bitcode memory buffer\n", stderr);
    abort();
  }

  size_t length = LLVMGetBufferSize(buffer);
  moonbit_bytes_t result =
      llvm_mbt_bitcode_copy_bytes(LLVMGetBufferStart(buffer), length);
  LLVMDisposeMemoryBuffer(buffer);
  return result;
}

/*
 * MoonBit extern: __llvm_parse_bitcode_from_file (internal/raw/BitReader.mbt).
 * `context` and NUL-terminated UTF-8 `path` are borrowed for this call.
 * On success (`*out_status == 0`), transfers ownership of `*out_module` to the
 * caller and returns empty diagnostic bytes. On read (`1`) or parse (`2`)
 * failure, sets `*out_module = NULL`, disposes all temporary buffers and
 * messages, and returns the diagnostic bytes.
 */
moonbit_bytes_t llvm_mbt_parse_bitcode_from_file(
    LLVMContextRef context, const char *path, LLVMModuleRef *out_module,
    int32_t *out_status) {
  moonbit_bytes_t err =
      llvm_mbt_parse_bitcode_file_impl(context, path, out_module, out_status);
  return err != NULL ? err : moonbit_make_bytes(0, 0);
}

/*
 * MoonBit extern: __llvm_parse_bitcode_from_bytes (internal/raw/BitReader.mbt).
 * `context` and `bitcode` bytes are borrowed for this call; LLVM copies the
 * byte range into a temporary buffer that is disposed before returning.
 * On success (`*out_failed == 0`), transfers ownership of `*out_module` to the
 * caller. On failure (`*out_failed == 1`), sets `*out_module = NULL` and
 * returns the captured diagnostic bytes.
 */
moonbit_bytes_t llvm_mbt_parse_bitcode_from_bytes(
    LLVMContextRef context, moonbit_bytes_t bitcode, LLVMModuleRef *out_module,
    LLVMBool *out_failed) {
  moonbit_bytes_t err = llvm_mbt_parse_bitcode_bytes_impl(
      context, bitcode, out_module, out_failed);
  return err != NULL ? err : moonbit_make_bytes(0, 0);
}

/*
 * MoonBit extern: __llvm_link_bitcode_from_file (internal/raw/Linker.mbt).
 * `dest` and NUL-terminated UTF-8 `path` are borrowed for this call.
 * Reads and parses the file into a transient LLVMModuleRef in `dest`'s context,
 * disposes the memory buffer, and links directly via LLVMLinkModules2 without
 * cloning. LLVMLinkModules2 unconditionally consumes the transient source
 * module on both success and failure. Sets `*out_status` to 0 (ok), 1 (read
 * failed), 2 (parse failed), or 3 (link failed).
 */
moonbit_bytes_t llvm_mbt_link_bitcode_from_file(
    LLVMModuleRef dest, const char *path, int32_t *out_status) {
  LLVMContextRef context = LLVMGetModuleContext(dest);
  LLVMModuleRef tmp_src = NULL;
  int32_t parse_status = LLVM_MBT_BITCODE_OK;
  moonbit_bytes_t parse_err = llvm_mbt_parse_bitcode_file_impl(
      context, path, &tmp_src, &parse_status);
  if (parse_status != LLVM_MBT_BITCODE_OK) {
    *out_status = parse_status;
    return parse_err != NULL ? parse_err : moonbit_make_bytes(0, 0);
  }

  LLVMBool link_failed = 0;
  moonbit_bytes_t link_err =
      llvm_mbt_link_owned_module_impl(dest, tmp_src, &link_failed);
  *out_status =
      link_failed ? LLVM_MBT_BITCODE_LINK_FAILED : LLVM_MBT_BITCODE_OK;
  return link_err != NULL ? link_err : moonbit_make_bytes(0, 0);
}

/*
 * MoonBit extern: __llvm_link_bitcode_from_bytes (internal/raw/Linker.mbt).
 * `dest` and `bitcode` bytes are borrowed for this call.
 * Parses `bitcode` into a transient LLVMModuleRef in `dest`'s context, disposes
 * the temporary memory buffer, and links directly via LLVMLinkModules2 without
 * cloning. LLVMLinkModules2 unconditionally consumes the transient source
 * module on both success and failure. Sets `*out_status` to 0 (ok), 2 (parse
 * failed), or 3 (link failed).
 */
moonbit_bytes_t llvm_mbt_link_bitcode_from_bytes(
    LLVMModuleRef dest, moonbit_bytes_t bitcode, int32_t *out_status) {
  LLVMContextRef context = LLVMGetModuleContext(dest);
  LLVMModuleRef tmp_src = NULL;
  LLVMBool parse_failed = 0;
  moonbit_bytes_t parse_err = llvm_mbt_parse_bitcode_bytes_impl(
      context, bitcode, &tmp_src, &parse_failed);
  if (parse_failed) {
    *out_status = LLVM_MBT_BITCODE_PARSE_FAILED;
    return parse_err != NULL ? parse_err : moonbit_make_bytes(0, 0);
  }

  LLVMBool link_failed = 0;
  moonbit_bytes_t link_err =
      llvm_mbt_link_owned_module_impl(dest, tmp_src, &link_failed);
  *out_status =
      link_failed ? LLVM_MBT_BITCODE_LINK_FAILED : LLVM_MBT_BITCODE_OK;
  return link_err != NULL ? link_err : moonbit_make_bytes(0, 0);
}

/*
 * MoonBit extern: __llvm_link_module_clone (internal/raw/Linker.mbt).
 * Both `dest` and `src` are borrowed and must belong to the same
 * LLVMContextRef. Clones `src` via LLVMCloneModule and passes only the
 * transient clone to LLVMLinkModules2, so `src` and every MoonBit wrapper
 * retaining `src`'s ModuleOwner remain valid on both success and failure.
 */
moonbit_bytes_t llvm_mbt_link_module_clone(
    LLVMModuleRef dest, LLVMModuleRef src, LLVMBool *out_failed) {
  LLVMModuleRef cloned = LLVMCloneModule(src);
  if (cloned == NULL) {
    *out_failed = 1;
    return llvm_mbt_bitcode_copy_z("LLVMCloneModule returned NULL");
  }
  moonbit_bytes_t err =
      llvm_mbt_link_owned_module_impl(dest, cloned, out_failed);
  return err != NULL ? err : moonbit_make_bytes(0, 0);
}
