/* Link the model and tokenizer into the program image.
   MODEL_BIN / TOK_BIN are file paths passed with -D. */
#define STR2(x) #x
#define STR(x) STR2(x)
#ifndef BLOB_SECTION
#define BLOB_SECTION .rodata.llm_blobs
#endif
    .section BLOB_SECTION,"a"
    .balign 64
    .global g_model
g_model:
    .incbin STR(MODEL_BIN)
    .global g_model_end
g_model_end:
    .balign 4
    .global g_tok
g_tok:
    .incbin STR(TOK_BIN)
    .global g_tok_end
g_tok_end:
