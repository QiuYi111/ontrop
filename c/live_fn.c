
#include <string.h>
#include "janet.h"
#include "live_fn.h"

static JanetTable *live_registry = NULL;

static Janet *live_roots = NULL;
static JanetArray *live_roots_arr = NULL;

static void live_registry_ensure(void) {
    if (!live_registry) {
        live_registry = janet_table(16);
        janet_gcroot(janet_wrap_table(live_registry));
    }
}

static int livefn_gc(void *data, size_t len) {
    (void) data;
    (void) len;
    return 0;
}

static int livefn_gcmark(void *data, size_t len) {
    (void) len;
    OntropLiveFn *lf = (OntropLiveFn *) data;
    janet_mark(lf->sym);
    janet_mark(lf->impl);
    return 0;
}

static void livefn_tostring(void *data, JanetBuffer *buffer) {
    OntropLiveFn *lf = (OntropLiveFn *) data;
    janet_buffer_push_cstring(buffer, "<live-fn ");
    if (janet_checktype(lf->sym, JANET_SYMBOL)) {
        JanetString s = janet_unwrap_symbol(lf->sym);
        janet_buffer_push_bytes(buffer, s, janet_string_length(s));
    } else {
        janet_buffer_push_cstring(buffer, "?");
    }
    janet_buffer_push_cstring(buffer, ">");
}

static int livefn_compare(void *lhs, void *rhs) {
    return lhs == rhs ? 0 : (lhs < rhs ? -1 : 1);
}

static int32_t livefn_hash(void *data, size_t len) {
    (void) len;
    uintptr_t x = (uintptr_t) data;
    return (int32_t) (x ^ (x >> 17));
}

static Janet livefn_call(void *data, int32_t argc, Janet *argv) {
    (void) data;
    (void) argc;
    (void) argv;

    janet_panic("live-fn used as a call target without VM unwrapping");
}

static void livefn_marshal(void *data, JanetMarshalContext *ctx) {
    OntropLiveFn *lf = (OntropLiveFn *) data;
    janet_marshal_abstract(ctx, data);
    const uint8_t *name = janet_unwrap_symbol(lf->sym);
    janet_marshal_size(ctx, (size_t) janet_string_length(name));
    janet_marshal_bytes(ctx, name, (size_t) janet_string_length(name));
}

static void *livefn_unmarshal(JanetMarshalContext *ctx) {
    size_t len = janet_unmarshal_size(ctx);
    uint8_t *buf = janet_smalloc(len ? len : 1);
    janet_unmarshal_bytes(ctx, buf, len);
    Janet sym = janet_wrap_symbol(janet_symbol(buf, (int32_t) len));
    janet_sfree(buf);
    OntropLiveFn *lf = ontrop_live_fn_intern(sym);
    janet_unmarshal_abstract_reuse(ctx, lf);
    return lf;
}

const JanetAbstractType ontrop_live_fn_type = {
    "ontrop/live-fn",
    livefn_gc,
    livefn_gcmark,
    NULL,
    NULL,
    livefn_marshal,
    livefn_unmarshal,
    livefn_tostring,
    livefn_compare,
    livefn_hash,
    NULL,
    livefn_call,
    NULL,
    NULL,
    NULL
};

void ontrop_live_fn_init(void) {
    live_registry_ensure();
    janet_register_abstract_type(&ontrop_live_fn_type);
}

OntropLiveFn *ontrop_live_fn_intern(Janet sym) {
    live_registry_ensure();
    Janet found = janet_table_get(live_registry, sym);
    if (janet_checktype(found, JANET_ABSTRACT)) {
        return (OntropLiveFn *) janet_unwrap_abstract(found);
    }
    OntropLiveFn *lf = (OntropLiveFn *) janet_abstract(&ontrop_live_fn_type, sizeof(OntropLiveFn));
    lf->sym = sym;
    lf->impl = janet_wrap_nil();
    Janet cell = janet_wrap_abstract(lf);
    janet_table_put(live_registry, sym, cell);
    return lf;
}

int ontrop_live_fn_is_cell(Janet x) {
    return janet_checktype(x, JANET_ABSTRACT) &&
           janet_abstract_type(janet_unwrap_abstract(x)) == &ontrop_live_fn_type;
}

Janet ontrop_live_fn_unwrap(Janet callee) {
    int guard = 0;
    while (janet_checktype(callee, JANET_ABSTRACT) &&
           janet_abstract_type(janet_unwrap_abstract(callee)) == &ontrop_live_fn_type) {
        OntropLiveFn *lf = (OntropLiveFn *) janet_unwrap_abstract(callee);
        Janet impl = lf->impl;
        if (janet_checktype(impl, JANET_NIL)) {
            /* Unbound cells are never called: nil is what dispose! writes, so a
               call means the symbol no longer has a live definition. */
            if (janet_checktype(lf->sym, JANET_SYMBOL) || janet_checktype(lf->sym, JANET_STRING)) {
                janet_panicf("undefined defun: %v", lf->sym);
            }
            janet_panic("undefined defun: <live-fn>");
        }
        if (impl.u64 == callee.u64) {
            janet_panicf("self-referential live-fn %v", lf->sym);
        }
        callee = impl;
        if (++guard > 64) janet_panic("live-fn unwrap loop");
    }
    return callee;
}

static Janet cfun_live_fn_intern(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);
    if (!janet_checktype(argv[0], JANET_SYMBOL)) janet_panic_type(argv[0], 0, JANET_SYMBOL);
    OntropLiveFn *lf = ontrop_live_fn_intern(argv[0]);
    return janet_wrap_abstract(lf);
}

static OntropLiveFn *get_livefn(const Janet *argv, int32_t n) {
    return (OntropLiveFn *) janet_getabstract(argv, n, &ontrop_live_fn_type);
}

static Janet cfun_live_fn_set(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 2);
    OntropLiveFn *lf = get_livefn(argv, 0);
    Janet impl = argv[1];
    /* nil is a legal unbind: the cell stays interned so a later bind on the
       same symbol revives every existing call site without a new lookup. */
    if (!janet_checktype(impl, JANET_NIL) &&
            !janet_checktypes(impl, JANET_TFLAG_FUNCTION | JANET_TFLAG_CFUNCTION)) {
        janet_panicf("live-fn-set!: expected a function or nil, got %v", impl);
    }
    lf->impl = impl;
    return impl;
}

static Janet cfun_live_fn_get(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);
    return get_livefn(argv, 0)->impl;
}

static Janet cfun_live_fn_sym(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);
    return get_livefn(argv, 0)->sym;
}

static Janet cfun_set_fn_name(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 2);
    JanetFunction *f = janet_getfunction(argv, 0);
    JanetString name;
    if (janet_checktype(argv[1], JANET_STRING)) {
        name = janet_unwrap_string(argv[1]);
    } else if (janet_checktype(argv[1], JANET_SYMBOL)) {
        name = janet_unwrap_symbol(argv[1]);
    } else {
        janet_panic_type(argv[1], 1, JANET_STRING);
    }
    if (f->def) f->def->name = name;
    return argv[0];
}

void ontrop_live_fn_register_cfuns(JanetTable *env) {
    janet_def(env, "ontrop/live-fn-intern", janet_wrap_cfunction(cfun_live_fn_intern), NULL);
    janet_def(env, "ontrop/live-fn-set!", janet_wrap_cfunction(cfun_live_fn_set), NULL);
    janet_def(env, "ontrop/live-fn-get", janet_wrap_cfunction(cfun_live_fn_get), NULL);
    janet_def(env, "ontrop/live-fn-sym", janet_wrap_cfunction(cfun_live_fn_sym), NULL);
    janet_def(env, "ontrop/set-fn-name!", janet_wrap_cfunction(cfun_set_fn_name), NULL);
}

static const char *live_fn_cfun_names[] = {
    "ontrop/live-fn-intern",
    "ontrop/live-fn-set!",
    "ontrop/live-fn-get",
    "ontrop/live-fn-sym",
    "ontrop/set-fn-name!",
    NULL
};

void ontrop_live_fn_register_image_dicts(JanetTable *env) {
    Janet lidv, midv;
    lidv = midv = janet_wrap_nil();
    janet_resolve(env, janet_csymbol("load-image-dict"), &lidv);
    janet_resolve(env, janet_csymbol("make-image-dict"), &midv);
    if (!janet_checktype(lidv, JANET_TABLE) || !janet_checktype(midv, JANET_TABLE)) {
        return;
    }
    JanetTable *lid = janet_unwrap_table(lidv);
    JanetTable *mid = janet_unwrap_table(midv);
    for (const char **p = live_fn_cfun_names; *p; p++) {
        JanetSymbol nm = janet_csymbol(*p);
        Janet v = janet_wrap_nil();
        janet_resolve(env, nm, &v);
        if (!janet_checktype(v, JANET_CFUNCTION)) continue;
        Janet key = janet_wrap_symbol(nm);
        janet_table_put(lid, key, v);
        janet_table_put(mid, v, key);
    }
}
