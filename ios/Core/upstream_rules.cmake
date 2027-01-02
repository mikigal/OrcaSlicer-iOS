# The desktop app's rules for which settings are enabled and shown. Nothing here is a copy: the code is taken from upstream's
# sources when CMake runs, and CMake runs again when they change.
#
# - ConfigManipulation.cpp is compiled as it is. It comes from the build folder, because in its own folder it would find the
#   headers of the real interface before the ones in ios/compat/desktop.
# - Tab.cpp needs all of wxWidgets, so only the functions with rules are taken from it. They are compiled unchanged inside
#   src/upstream_rules.cpp.
#
# A function that is missing here stops the build. test_setting_rules.cpp finds rules in functions that are not listed.
set(gui_dir "${REPO_DIR}/src/slic3r/GUI")
set(rules_dir "${CMAKE_CURRENT_BINARY_DIR}/upstream_rules")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${gui_dir}/Tab.cpp")
configure_file("${gui_dir}/ConfigManipulation.cpp" "${rules_dir}/ConfigManipulation.cpp" COPYONLY)
file(READ "${gui_dir}/Tab.cpp" tab_source)

# The text of a function that starts with `head` at the start of a line. Upstream closes functions in the first column.
function(read_function head result)
    string(FIND "${tab_source}" "\n${head}\n{\n" start)
    if (start EQUAL -1)
        message(FATAL_ERROR "Tab.cpp has no function \"${head}\" any more. Look for the rules for settings that were in it, "
                            "and update ios/Core/upstream_rules.cmake.")
    endif ()
    string(SUBSTRING "${tab_source}" 0 ${start} before)
    string(REGEX REPLACE "[^\n]+" "" before "${before}")
    string(LENGTH "${before}" line)
    math(EXPR line "${line} + 2")
    string(SUBSTRING "${tab_source}" ${start} -1 text)
    string(FIND "${text}" "\n}\n" end)
    math(EXPR end "${end} + 3")
    string(SUBSTRING "${text}" 0 ${end} text)
    set(${result} "#line ${line} \"${gui_dir}/Tab.cpp\"${text}" PARENT_SCOPE)
endfunction()

set(rules "")
foreach (head IN ITEMS
        "void TabPrint::toggle_options()"
        "void TabFilament::update_filament_overrides_page(const DynamicPrintConfig* printers_config)"
        "void TabFilament::toggle_options()"
        "std::vector<InputShaperType> input_shaper_types_for_flavor(GCodeFlavor flavor)"
        "void TabPrinter::update_input_shaper_menu(GCodeFlavor flavor)"
        "void TabPrinter::toggle_options()"
        "PageShp TabPrinter::build_kinematics_page()"
        "static void toggle_compatible_condition(Tab& tab, const std::string& key, bool enabled)"
        "void Tab::compatible_widget_reload(PresetDependencies &deps)")
    read_function("${head}" text)
    string(APPEND rules "${text}\n")
endforeach ()

# The condition for the page "Motion ability".
set(build_pages "void TabPrinter::build_unregular_pages(bool from_initial_build/* = false*/)")
read_function("${build_pages}" text)
if (NOT text MATCHES "bool[\t ]+is_marlin_flavor = ([^;]+);")
    message(FATAL_ERROR "Tab.cpp decides in another way when to show the page \"Motion ability\". Update ios/Core/upstream_rules.cmake.")
endif ()
string(APPEND rules "bool has_kinematics_page(GCodeFlavor flavor)\n{\n    return ${CMAKE_MATCH_1};\n}\n\n")

# Rows with several settings: what is taken from get_option() until the row is added.
string(APPEND rules "const std::vector<std::vector<std::string>> &rows()\n{\n    static const std::vector<std::vector<std::string>> ROWS = {\n")
set(row_count 0)
foreach (head IN ITEMS "void TabPrint::build()" "void TabFilament::build()" "void TabPrinter::build_fff()"
        "PageShp TabPrinter::build_kinematics_page()" "${build_pages}")
    read_function("${head}" text)
    string(REGEX REPLACE "//[^\n]*" "" text "${text}")
    string(REGEX MATCHALL "get_option\\(\"[a-zA-Z0-9_]+\"|append_line\\(|append_single_option_line\\(" tokens "${text}")
    set(row "")
    foreach (token IN LISTS tokens)
        if (token MATCHES "\"([a-zA-Z0-9_]+)\"")
            list(APPEND row "\"${CMAKE_MATCH_1}\"")
            continue()
        endif ()
        list(LENGTH row length)
        if (token STREQUAL "append_line(" AND length GREATER 1)
            list(JOIN row ", " row)
            string(APPEND rules "        {${row}},\n")
            math(EXPR row_count "${row_count} + 1")
        endif ()
        set(row "")
    endforeach ()
endforeach ()
string(APPEND rules "    };\n    return ROWS;\n}\n")
if (row_count EQUAL 0)
    message(FATAL_ERROR "No row with several settings was found in Tab.cpp. Update ios/Core/upstream_rules.cmake.")
endif ()

# Only a changed file is written, so that nothing is compiled without need.
file(WRITE "${rules_dir}/upstream_rules.inc.new" "${rules}")
configure_file("${rules_dir}/upstream_rules.inc.new" "${rules_dir}/upstream_rules.inc" COPYONLY)

set(rules_sources src/upstream_rules.cpp "${REPO_DIR}/ios/compat/desktop/desktop.cpp" "${rules_dir}/ConfigManipulation.cpp")
target_sources(slicer_core PRIVATE src/upstream_rules.hpp ${rules_sources})
set_source_files_properties(${rules_sources} PROPERTIES
    INCLUDE_DIRECTORIES "${REPO_DIR}/ios/compat/desktop;${rules_dir}"
    COMPILE_DEFINITIONS SLIC3R_CURRENTLY_COMPILING_GUI_MODULE)
set_source_files_properties(src/upstream_rules.cpp PROPERTIES OBJECT_DEPENDS "${rules_dir}/upstream_rules.inc")
