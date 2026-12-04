#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "janet.h"
#include "live_fn.h"
#include "inflate.h"
#include "ontrop_image.h"

static Janet cfun_ontrop_inflate(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 2);
    JanetByteView src = janet_getbytes(argv, 0);
    int64_t raw_size = janet_getinteger64(argv, 1);
    if (raw_size < 0 || raw_size > (int64_t)(64 * 1024 * 1024)) {
        janet_panic("ontrop/inflate: invalid raw size");
    }
    uint8_t *buf = janet_string_begin((int32_t)raw_size);
    size_t out_len = 0;
    if (ontrop_inflate(src.bytes, (size_t)src.len, buf, (size_t)raw_size, &out_len) != 0) {
        janet_panic("ontrop/inflate: corrupt deflate stream");
    }
    if (out_len != (size_t)raw_size) {
        janet_panicf("ontrop/inflate: size mismatch (%zu != %lld)", out_len, (long long)raw_size);
    }
    return janet_wrap_string(janet_string_end(buf));
}

int main(int argc, char **argv) {
    janet_init();

    JanetTable *env = janet_core_env(NULL);
    ontrop_live_fn_init();
    ontrop_live_fn_register_cfuns(env);
    janet_def(env, "ontrop/inflate", janet_wrap_cfunction(cfun_ontrop_inflate),
              "Decompress raw DEFLATE bytes given expected raw size.");

    JanetArray *jargs = janet_array(argc);
    for (int i = 0; i < argc; i++) {
        janet_array_push(jargs, janet_cstringv(argv[i]));
    }

    Janet entry = janet_unmarshal(
        ontrop_image,
        ontrop_image_len,
        0,
        janet_env_lookup(env),
        NULL
    );

    if (!janet_checktype(entry, JANET_FUNCTION)) {
        fprintf(stderr, "ontrop: image entry is not a function\n");
        janet_deinit();
        return 1;
    }

    JanetFunction *fn = janet_unwrap_function(entry);
    int fn_argc = argc > 1 ? argc - 1 : 0;
    const Janet *fn_argv = argc > 1 ? (jargs->data + 1) : NULL;
    JanetFiber *fiber = janet_fiber(fn, 64, fn_argc, fn_argv);
    janet_gcroot(janet_wrap_fiber(fiber));

    JanetTable *fenv = janet_table(4);
    fenv->proto = env;
    janet_table_put(fenv, janet_ckeywordv("args"), janet_wrap_array(jargs));
    if (argc > 0) {
        janet_table_put(fenv, janet_ckeywordv("executable"), janet_cstringv(argv[0]));
    }
    fiber->env = fenv;

    int status = janet_loop_fiber(fiber);
    janet_deinit();
    return status;
}
