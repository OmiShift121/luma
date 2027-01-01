idf_component_register(SRCS "bench.c" "plain.c" INCLUDE_DIRS ".")
target_compile_options(${COMPONENT_LIB} PRIVATE -O3 -fno-lto)
find_program(LUMA luma REQUIRED)
set(audio "${CMAKE_CURRENT_SOURCE_DIR}/audio.lm")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${audio}")

# The exact same workload with a distinct link name for the portable baseline.
file(READ "${audio}" source)
string(REPLACE "function process16(" "function portable16(" portable "${source}")
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/portable.lm" "${portable}")
function(luma_component name target input)
    set(output "${CMAKE_CURRENT_BINARY_DIR}/${name}.c")
    add_custom_command(OUTPUT "${output}"
        COMMAND "${LUMA}" build --release --target "${target}" "${input}" -o "${output}"
        DEPENDS "${LUMA}" "${input}"
        VERBATIM)
    target_sources(${COMPONENT_LIB} PRIVATE "${output}")
endfunction()
luma_component(audio esp32s3-c "${audio}")
luma_component(portable linux-kernel-c "${CMAKE_CURRENT_BINARY_DIR}/portable.lm")
luma_component(checks esp32s3-c "${CMAKE_CURRENT_SOURCE_DIR}/checks.lm")
