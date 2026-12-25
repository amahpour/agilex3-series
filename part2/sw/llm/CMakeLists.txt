# llama2.c on the Nios V. Configure with:
#   -DLLM_SRC=llm.c|llmq.c -DMODEL_BIN=<path> -DTOK_BIN=<path>
#   [-DLLM_STEPS=256] [-DLLM_TEMP=0.0f] [-DLLM_PROMPT="Once upon a time"] [-DLLM_EXTRA=...]
cmake_minimum_required(VERSION 3.14)
set(BSP_DIR ../bsp CACHE STRING "")
add_subdirectory(${BSP_DIR} bsp)
include(${BSP_DIR}/toolchain.cmake)
project(llm)
enable_language(ASM)
enable_language(C)
set(LLM_STEPS 256 CACHE STRING "")
set(LLM_TEMP 0.0f CACHE STRING "")
set(LLM_PROMPT "Once upon a time" CACHE STRING "")
set(LLM_EXTRA "" CACHE STRING "")
set(LLM_DEFS "" CACHE STRING "")
add_executable(llm.elf ${LLM_SRC} blobs.S niosv_fixes.c ${LLM_EXTRA_SRCS})
target_compile_definitions(llm.elf PRIVATE
    LLM_STEPS=${LLM_STEPS} LLM_TEMPERATURE=${LLM_TEMP} "LLM_PROMPT=\"${LLM_PROMPT}\""
    MODEL_BIN=${MODEL_BIN} TOK_BIN=${TOK_BIN} ${LLM_DEFS})
target_compile_options(llm.elf PRIVATE -w ${LLM_EXTRA})
set_source_files_properties(blobs.S PROPERTIES OBJECT_DEPENDS "${MODEL_BIN};${TOK_BIN}")
target_link_libraries(llm.elf PRIVATE
    -Wl,--wrap=powf -T "${BspLinkerScript}" -nostdlib "${ExtraArchiveLibraries}"
    -Wl,--start-group "${BspLibraryName}" -lc -lstdc++ -lgcc -lm -Wl,--end-group)
