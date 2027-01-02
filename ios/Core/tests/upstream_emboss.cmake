# The desktop app's functions that make the meshes of texts and drawings, so that test_emboss_desktop.cpp can compare ours with them.
# They are taken from upstream's sources when CMake runs, like the rules in ../upstream_rules.cmake.
set(gui_dir "${REPO_DIR}/src/slic3r/GUI")
set(upstream_dir "${CMAKE_CURRENT_BINARY_DIR}/upstream_emboss")
set(functions "")

# Adds the functions that start with these lines. Upstream closes functions in the first column.
function(take_functions file)
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${gui_dir}/${file}")
    file(READ "${gui_dir}/${file}" source)
    foreach (head IN LISTS ARGN)
        string(FIND "${source}" "\n${head}" start REVERSE) # before it can be a declaration
        if (start EQUAL -1)
            message(FATAL_ERROR "${file} has no \"${head}\" any more. Look for what replaced it, compare it with ios/Core/src/emboss.cpp, "
                                "and update ios/Core/tests/upstream_emboss.cmake.")
        endif ()
        string(SUBSTRING "${source}" ${start} -1 text)
        string(FIND "${text}" "\n}\n" end)
        math(EXPR end "${end} + 3")
        string(SUBSTRING "${text}" 0 ${end} text)
        string(APPEND functions "${text}")
    endforeach ()
    set(functions "${functions}" PARENT_SCOPE)
endfunction()

take_functions(TextLines.cpp
    "TextLines select_closest_contour("
    "inline Eigen::AngleAxis<double> get_rotation()"
    "void TextLinesModel::init("
    "double TextLinesModel::calc_line_height_in_mm(")
take_functions(Jobs/EmbossJob.cpp
    "std::vector<BoundingBoxes> create_line_bounds("
    "template<typename Fnc> TriangleMesh create_mesh_per_glyph("
    "TriangleMesh try_create_mesh("
    "OrthoProject create_projection_for_cut("
    "OrthoProject3d create_emboss_projection("
    "indexed_triangle_set cut_surface_to_its("
    "TriangleMesh cut_per_glyph_surface("
    "TriangleMesh cut_surface("
    "SurfaceVolumeData::ModelSources create_sources(")
foreach (head IN ITEMS try_create_mesh cut_surface) # their first line is not in what was taken
    string(REPLACE "\nTriangleMesh ${head}(" "\ntemplate<typename Fnc> TriangleMesh ${head}(" functions "${functions}")
endforeach ()

# Only a changed file is written, so that nothing is compiled without need.
file(WRITE "${upstream_dir}/functions.inc.new" "${functions}")
configure_file("${upstream_dir}/functions.inc.new" "${upstream_dir}/functions.inc" COPYONLY)
set_source_files_properties(test_emboss_desktop.cpp PROPERTIES INCLUDE_DIRECTORIES "${REPO_DIR}/ios/Core/src;${upstream_dir}"
    OBJECT_DEPENDS "${upstream_dir}/functions.inc")
