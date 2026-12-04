
#ifndef ONTROP_LIVE_FN_H
#define ONTROP_LIVE_FN_H

#include "janet.h"

typedef struct {
    Janet sym;
    Janet impl;
} OntropLiveFn;

extern const JanetAbstractType ontrop_live_fn_type;

void ontrop_live_fn_init(void);

void ontrop_live_fn_register_cfuns(JanetTable *env);

void ontrop_live_fn_register_image_dicts(JanetTable *env);

OntropLiveFn *ontrop_live_fn_intern(Janet sym);

Janet ontrop_live_fn_unwrap(Janet callee);

int ontrop_live_fn_is_cell(Janet x);

static inline Janet ontrop_unwrap_live_fn(Janet x) {
    if (janet_checktype(x, JANET_ABSTRACT) &&
            janet_abstract_type(janet_unwrap_abstract(x)) == &ontrop_live_fn_type) {
        return ontrop_live_fn_unwrap(x);
    }
    return x;
}

#endif
