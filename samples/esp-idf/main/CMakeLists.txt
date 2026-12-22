# The C glue, then app.bi (and every .bi file beside it) compiled by bic to
# one object for the project's chip. -DBIC=path names a bic outside PATH.
idf_component_register(SRCS "wifi.c"
    PRIV_REQUIRES esp_wifi esp_event esp_netif nvs_flash lwip esp_timer esp_hw_support esp_system heap)

if(NOT BIC)
    set(BIC bic)
endif()
file(GLOB_RECURSE bismuth_sources CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/*.bi")
set(app "${CMAKE_CURRENT_BINARY_DIR}/app.o")
add_custom_command(OUTPUT "${app}"
    COMMAND "${BIC}" build -Os --library --target "${IDF_TARGET}" -o "${app}" "${CMAKE_CURRENT_SOURCE_DIR}/app.bi"
    DEPENDS ${bismuth_sources}
    COMMENT "bic app.bi (${IDF_TARGET})"
    VERBATIM)
target_sources(${COMPONENT_LIB} PRIVATE "${app}")
set_source_files_properties("${app}" PROPERTIES EXTERNAL_OBJECT TRUE GENERATED TRUE)
