# Third-party code in the app

The app shows these licences under Settings, About, Third-Party Licenses. They are in `ios/App/Licenses`: 53 entries, of which 30 are libraries, 15 are pieces of code embedded in them with their own terms, and 8 are adapted inside `src/libslic3r`. OrcaSlicer and its parents (Slic3r, PrusaSlicer, Bambu Studio, SuperSlicer) are in the credits instead.

Check this file whenever a dependency is added or upstream is upgraded, and again with the first Release build. It is an engineering summary from 2027-01-01, not legal advice.

Basis: symbols of `SlicerCore.xcframework/ios-arm64` compared with every archive on the link line, and the headers recorded by the builds. No Release app with the real core exists yet; dead stripping may remove more there.

## In the tree, not in the app
- **OpenCV 4.14.0, NLopt 2.5.0**: on the link line, but 0 of 172 and 0 of 37 object files are pulled in, because nothing calls `TextureToColor`, `Arrange` and similar. They come in as soon as the app uses those.
- libgmpxx, OCCT's TKDE, most Boost libraries: linked, nothing pulled in.
- Shiny: only its empty macros. Dear ImGui: only `imstb_truetype.h`.
- earcut, hidapi, hints, imguizmo, md4c, mdns, minilzo, pybind11, stb_dxt, `deps_src/qhull` (7.2): not compiled.
- poly2tri, Clipper, unzip, OpenDDL parser in Assimp: compiled, not pulled in. pugixml, Open3DGC, stb, zip: no symbols.
- OpenVDB, OpenSSL: replaced by `ios/compat`. Blosc, OpenEXR, CURL, DataChannel, FFmpeg, GLFW, SLVS, Python, wxWidgets, wxInspector, WebView2: not built for iOS.
- zlib, iconv, libc++: Apple's system libraries, not shipped.

## Compatibility with AGPLv3
No licence found that forbids the combination. Compatible: GPLv3 parts (CGAL, MCUT, MaxFlow) through section 13; ADMesh as "version 2 or later"; GMP, MPFR, libnest2d (LGPLv3); MPL-2.0 (no "Incompatible With Secondary Licenses" notice in Eigen, libigl, CDT); Apache-2.0.
- **OCCT, SuperFastHash (LGPL-2.1)**: compatible through section 3, which allows GPLv3. OCCT's exception adds permission for header code and asks for a prominent notice.
- **Not in the app**: SIFT/SURF (OpenCV is built with core, imgproc and imgcodecs only, non-free off), Triangle, TetGen, the "research only" MaxFlow.

Needs a decision or care:
1. **MCUT** prints "may not be sold or included in commercial products without a license" at run time; the string is in the binary. Its files and LICENSE.txt offer the GPL, which allows sale, so the message contradicts the licence.
2. **FilamentMixer** (MIT) is a polynomial fitted to the output of Mixbox, which is CC BY-NC 4.0. Its author says no Mixbox code or data is included. Whether the fit is a derived work is a legal question I cannot settle.
3. **Unicode ConvertUTF** in OCCT: permits use and copying "in products supporting the Unicode Standard", but does not mention changes. Old and widely used, not on the FSF's list.
4. **Qhull**: own terms, not on the FSF's list. They ask for the licence text and a pointer to www.qhull.org; I see no conflict, but found no authority for it.
5. **visvalingam_simplify** (BSD-2-Clause): upstream dropped the notice the licence asks for.

Required sentences: IJG ("based in part on the work of the Independent JPEG Group"), OCCT notice, Qhull source pointer.

## Not verified
- No licence text in the tree: ADMesh, Clipper2, libigl, libnoise (standard text copied from another library), semver.c, shared_ptr, visvalingam_simplify, irrXML, Math-PlanePath (fetched from upstream on 2027-01-01). See `notes`.
- No version found: ADMesh, libnest2d, NanoSVG, CDT, UTF8-CPP. No copyright holder in the files: CDT.
- Terms unknown, a few lines each: Möller's `raytri.c` (`AABBTreeIndirect.hpp`), a formula from VisiLibity (`Point.cpp`). `ArcWelder.cpp` names ArcWelderLib (AGPLv3) but holds no code; the origin of `ArcWelder.hpp` was not traced.
- Shipped data (`resources/profiles`, `info`, `flush`, with printer pictures and models) was not checked.
- Apple's App Store terms against GPL/AGPL code of other owners: not examined.

## Notes on single entries

- **ADMesh**: Used here under version 3 ("or any later version"), because version 2 alone cannot be combined with AGPLv3. The tree has only the notice in the file headers, no COPYING and no AUTHORS file; the GPLv3 text is the copy from GMP. Text: deps_src/admesh/stl.h lines 1-21; ios/build/iphoneos/deps/dep_GMP-prefix/src/dep_GMP/COPYINGv3. Parts are unmodified, joined with "=====" lines.
- **Anti-Grain Geometry**: Dual: Anti-Grain Geometry Public License (one paragraph, no SPDX id) or Modified BSD. The file contains both; either works. Text: deps_src/agg/copying.
- **Assimp**: The LICENSE file says 2006-2021, the source files 2006-2024. Its last section covers Poly2Tri, which is not in the app. Embedded code with its own terms is listed separately: RapidJSON, UTF8-CPP, irrXML, SuperFastHash. include/assimp/Compiler/pstdint.h (BSD-3-Clause, Paul Hsieh) is included but only forwards to <stdint.h>. Text: ios/build/iphoneos/deps/dep_Assimp-prefix/src/dep_Assimp/LICENSE.
- **Bison parser skeleton**: The exception lets a program that contains the skeleton use any terms. Only the notice is included; the GPLv3 text itself is in "texts/CGAL.txt". Text: ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/src/DataExchange/TKDESTEP/StepFile/step.tab.cxx lines 14-44.
- **Boost**: BSL needs no notice in object code. Of the headers used, 9 carry extra permissive notices; the two that are really instantiated have their own entries (SGI STL red-black tree, Nyffenegger base64), pdqsort was relicensed under BSL. Linked but nothing pulled in: log_setup, atomic, container, context, coroutine, date_time, exception, program_options, random, serialization. Text: ios/build/iphoneos/deps/dep_Boost-prefix/src/dep_Boost/LICENSE_1_0.txt.
- **CDT**: MCUT's LICENSE.txt says the files are dual licensed under MPL-2.0 and GPL. The copyright holders were not determined. Text: deps_src/mcut/include/mcut/internal/cdt/LICENSE.txt.
- **cereal**: Only the binary archive is used; the RapidJSON, RapidXML and base64 copies in cereal/external are not compiled. Text: ios/build/iphoneos/deps/dep_Cereal-prefix/src/dep_Cereal/LICENSE.
- **CGAL**: SPDX ids of the 1100 headers: 838 LGPL-3.0-or-later OR commercial, 230 GPL-3.0-or-later OR commercial, 29 LGPL-3.0-or-later (CORE, included but no symbols), 1 GPL-3.0-or-later (MaxFlow), 1 (GPL-3.0-or-later OR commercial) AND MIT (Polyhedral_envelope.h), 1 BSL-1.0. GPL packages really instantiated include Polygon mesh processing (corefinement, hole filling, repair), AABB tree and Surface mesh segmentation, so the GPL applies to the whole. The free option is used, not the commercial one. Text: ios/build/iphoneos/deps/dep_CGAL-prefix/src/dep_CGAL/LICENSE; ios/build/iphoneos/deps/dep_CGAL-prefix/src/dep_CGAL/LICENSE.GPL; ios/build/iphoneos/deps/dep_CGAL-prefix/src/dep_CGAL/LICENSE.LGPL. Parts are unmodified, joined with "=====" lines.
- **Clipper**: 128-bit arithmetic only; the polygon library in the app is Clipper2. No Clipper 1 symbols. Text: src/libslic3r/Int128.hpp lines 1-38; ios/build/iphoneos/deps/dep_Boost-prefix/src/dep_Boost/LICENSE_1_0.txt. Parts are unmodified, joined with "=====" lines.
- **Clipper2**: Changed by Orca (node allocation through tbbmalloc). The tree has only file headers that point to boost.org/LICENSE_1_0.txt; the text is Boost's copy and is identical to the LICENSE file in the Clipper2 repository. Text: ios/build/iphoneos/deps/dep_Boost-prefix/src/dep_Boost/LICENSE_1_0.txt.
- **CuraEngine**: The full text is the AGPLv3 from the repository root. Text: src/libslic3r/Arachne/SkeletalTrapezoidation.cpp lines 1-2; src/libslic3r/Arachne/utils/SparseGrid.hpp lines 1-3; src/libslic3r/Support/TreeModelVolumes.cpp lines 1-7; LICENSE.txt. Parts are unmodified, joined with "=====" lines.
- **Delabella**: Text: ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/src/ModelingAlgorithms/TKMesh/BRepMesh/delabella.cpp lines 1-26.
- **Draco**: No NOTICE file. The sections after the Apache text cover documentation assets that are not in the app. Text: ios/build/iphoneos/deps/dep_Draco-prefix/src/dep_Draco/LICENSE.
- **Eigen**: Small parts of included headers have other permissive terms: MKL_support.h (BSD-3-Clause, Intel, only macros), BFloat16.h (Apache-2.0, TensorFlow Authors, no symbols in the app), InverseSize4.h (Intel, permissive, no symbols; may be inlined), SparseLU files (SuperLU, Xerox, no symbols). Their texts: COPYING.BSD and COPYING.APACHE in dep_Eigen and the file headers. No LGPL code is left in this version. Text: ios/build/iphoneos/deps/dep_Eigen-prefix/src/dep_Eigen/COPYING.MPL2.
- **Expat**: Contains siphash.h (CC0-1.0, no notice needed). Text: ios/build/iphoneos/deps/dep_EXPAT-prefix/src/dep_EXPAT/COPYING.
- **Fast Envelope**: The file as a whole is (GPL-3.0-or-later OR commercial) AND MIT. The name is from the paper cited there; the notice names none. Text: ios/build/iphoneos/prefix/include/CGAL/Polyhedral_envelope.h lines 12-34.
- **fast_float**: Text: deps_src/fast_float/fast_float.h lines 1-36.
- **FilamentMixer**: A polynomial fitted to the output of Mixbox, which has non-commercial terms. See report.md. Text: src/libslic3r/FilamentMixerModel.hpp lines 1-38.
- **flex**: Text: ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/src/FoundationClasses/TKernel/FlexLexer/FlexLexer.h lines 1-28.
- **glu-libtess**: Text: deps_src/glu-libtess/src/tess.c lines 1-29.
- **GMP**: Used under LGPLv3, which refers to the GPLv3 text, so both are included. Text: ios/build/iphoneos/deps/dep_GMP-prefix/src/dep_GMP/COPYING.LESSERv3; ios/build/iphoneos/deps/dep_GMP-prefix/src/dep_GMP/COPYINGv3. Parts are unmodified, joined with "=====" lines.
- **irrXML**: fast_atof.h refers to irrXML.h for the terms, which Assimp 5.4.3 no longer contains. The text was fetched from Assimp 5.0.1 on 2027-01-01. Text: ios/build/iphoneos/deps/dep_Assimp-prefix/src/dep_Assimp/include/assimp/fast_atof.h lines 3-5; fetched from upstream: https://raw.githubusercontent.com/assimp/assimp/v5.0.1/contrib/irrXML/irrXML.h lines 123-147. Parts are unmodified, joined with "=====" lines.
- **JSON for Modern C++**: The Loitsch and Hoehrmann parts are also MIT (Hoehrmann's terms are only linked in the file, http://bjoern.hoehrmann.de/utf-8/decoder/dfa/, not checked). Hedley by Evan Nemerson is CC0-1.0. Text: deps_src/nlohmann/json.hpp lines 1-28.
- **libigl**: The igl/copyleft/cgal files in use are MPL-2.0 themselves; libigl marks them copyleft because they need CGAL's GPL parts. The licence file is missing in the tree, the text is Eigen's copy of MPL-2.0. Contains tinyply 2.3.2 by Dimitri Diakopoulos (public domain, igl/tinyply.h). igl/triangle, igl/copyleft/tetgen, embree, mosek and matlab are not compiled. Text: ios/build/iphoneos/deps/dep_Eigen-prefix/src/dep_Eigen/COPYING.MPL2.
- **libjpeg-turbo**: The IJG licence requires this sentence in the documentation: "This software is based in part on the work of the Independent JPEG Group." The TurboJPEG API (the BSD part) is not linked; SIMD code is under Zlib, which LICENSE.md calls covered by the IJG terms. Text: ios/build/iphoneos/deps/dep_JPEG-prefix/src/dep_JPEG/LICENSE.md; ios/build/iphoneos/deps/dep_JPEG-prefix/src/dep_JPEG/README.ijg. Parts are unmodified, joined with "=====" lines.
- **libnest2d**: No file says "or any later version", so the SPDX id is the strict reading. LGPLv3 refers to the GPLv3 text, so both are included. Text: deps_src/libnest2d/LICENSE.txt; ios/build/iphoneos/deps/dep_GMP-prefix/src/dep_GMP/COPYINGv3. Parts are unmodified, joined with "=====" lines.
- **libnoise**: The archive has no COPYING.txt although the files refer to it; the LGPL-2.1 text is the copy from Open CASCADE. Text: ios/build/iphoneos/deps/dep_libnoise-prefix/src/dep_libnoise/src/noisegen.cpp lines 1-21; ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/LICENSE_LGPL_21.txt. Parts are unmodified, joined with "=====" lines.
- **libpng**: Symbols are renamed with the prefix prusaslicer_. The MIT and MIT-0 files in its LICENSES folder are for files that are not compiled. Text: ios/build/iphoneos/deps/dep_PNG-prefix/src/dep_PNG/LICENSE.
- **Math-PlanePath**: The tree gives only the address. Notice fetched from CPAN on 2027-01-01. Text: fetched from upstream: https://fastapi.metacpan.org/v1/source/KRYDE/Math-PlanePath-122/lib/Math/PlanePath/HilbertCurve.pm lines 1-17; ios/build/iphoneos/deps/dep_GMP-prefix/src/dep_GMP/COPYINGv3. Parts are unmodified, joined with "=====" lines.
- **MathGeoLib**: The tree gives only the address. Licence and copyright are from the header of Triangle.cpp on GitHub (read 2027-01-01); the Apache text is oneTBB's copy. Text: ios/build/iphoneos/deps/dep_TBB-prefix/src/dep_TBB/LICENSE.txt.
- **MaxFlow**: Originally GPL-2.0-or-later or proprietary, relicensed for CGAL. Not the older "research only" version. Text: ios/build/iphoneos/prefix/include/CGAL/Surface_mesh_segmentation/internal/auxiliary/graph.h lines 1-60; ios/build/iphoneos/deps/dep_GMP-prefix/src/dep_GMP/COPYINGv3. Parts are unmodified, joined with "=====" lines.
- **MCUT**: Dual: GPL or commercial; the GPL option is used. source/kernel.cpp prints "MCUT is copyrighted and may not be sold or included in commercial products without a license." at run time, see report.md. CDT and Shewchuk's predicates inside it are listed separately. Text: deps_src/mcut/source/mcut.cpp lines 1-21; deps_src/mcut/LICENSE.txt; deps_src/mcut/LICENSE.GPL.txt. Parts are unmodified, joined with "=====" lines.
- **miniz**: Changed by Prusa Research, see README-Prusa.txt. Text: deps_src/miniz/LICENSE.
- **MPFR**: LGPLv3 refers to the GPLv3 text, so both are included. Text: ios/build/iphoneos/deps/dep_MPFR-prefix/src/dep_MPFR/COPYING.LESSER; ios/build/iphoneos/deps/dep_MPFR-prefix/src/dep_MPFR/COPYING. Parts are unmodified, joined with "=====" lines.
- **NanoSVG**: nanosvgrast.h is not compiled. Text: deps_src/nanosvg/nanosvg.h lines 1-27.
- **Nyffenegger base64**: Zlib-style wording ("source code" instead of "software"). Text: ios/build/iphoneos/prefix/include/boost/beast/core/detail/base64.ipp lines 10-36.
- **oneTBB**: No NOTICE file. third-party-programs.txt in its source (ITT, hwloc, a Python pool, gperftools, Tachyon, doctest) does not concern the app: all 104 source files behind the linked objects carry only Intel's notice, and there are no ITT or hwloc symbols. Text: ios/build/iphoneos/deps/dep_TBB-prefix/src/dep_TBB/LICENSE.txt.
- **Open CASCADE Technology**: Built with two patches from deps/OCCT. The exception asks for a prominent notice that the software uses Open CASCADE Technology. Compatible with AGPLv3 through section 3 of LGPL-2.1, see report.md. Embedded code with its own terms is listed separately: Delabella, flex, Bison parser skeleton, David M. Gay strtod, Unicode ConvertUTF. Text: ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/OCCT_LGPL_EXCEPTION.txt; ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/LICENSE_LGPL_21.txt. Parts are unmodified, joined with "=====" lines.
- **Qhull**: Its terms ask for a copy of this text with every program that includes Qhull, and a notice that the original source can be had from www.qhull.org. The older copy in deps_src/qhull (7.2) is not built, because CMake finds the downloaded one. Text: ios/build/iphoneos/deps/dep_Qhull-prefix/src/dep_Qhull/COPYING.txt.
- **QOI**: Text: deps_src/qoi/qoi.h lines 1-26.
- **RapidJSON**: The JSON License part covers only bin/jsonchecker, which is not in the app. msinttypes (BSD) is for old Visual C++ only. Text: ios/build/iphoneos/deps/dep_Assimp-prefix/src/dep_Assimp/contrib/rapidjson/license.txt.
- **semver.c**: The tree says only "MIT licensed". The licence text is not from the tree: it was fetched from the upstream repository on 2027-01-01. Text: deps_src/semver/semver.h lines 1-6; fetched from upstream: https://raw.githubusercontent.com/h2non/semver.c/master/LICENSE. Parts are unmodified, joined with "=====" lines.
- **SGI STL red-black tree**: Permissive, close to HPND; I found no exact SPDX id. Asks for the notice in the documentation. Text: ios/build/iphoneos/prefix/include/boost/multi_index/detail/ord_index_impl.hpp lines 1-35.
- **shared_ptr (SRombauts)**: The file refers to a LICENSE.txt that is not in the tree. Text fetched from the upstream repository on 2027-01-01. Text: src/libslic3r/clonable_ptr.hpp lines 6-17; fetched from upstream: https://raw.githubusercontent.com/SRombauts/shared_ptr/master/LICENSE.txt. Parts are unmodified, joined with "=====" lines.
- **Shewchuk predicates**: These are only the predicates. His mesh generator Triangle, which has non-commercial terms, is not in the tree. Text: deps_src/mcut/source/shewchuk.c lines 1-42.
- **Small-Area-Flow-Comp**: "Based on original work licensed under the GPLv3"; whether "or later" applies was not checked, so this is the strict reading. Text: src/libslic3r/GCode/SmallAreaInfillFlowCompensator.cpp lines 1-8; ios/build/iphoneos/deps/dep_GMP-prefix/src/dep_GMP/COPYINGv3. Parts are unmodified, joined with "=====" lines.
- **stb_truetype**: MIT alternative used. It is the only file of deps_src/imgui in the app. Text: deps_src/imgui/imstb_truetype.h lines 4869-4912.
- **strtod (David M. Gay)**: Text: ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/src/FoundationClasses/TKernel/Standard/Standard_Strtod.cxx lines 1-18.
- **SuperFastHash**: Assimp does not name a licence. The author's page http://www.azillionmonkeys.com/qed/hash.html (read 2027-01-01) offers it under his "derivative license" or the LGPL 2.1; the LGPL option fits here. See report.md. Text: ios/build/iphoneos/deps/dep_Assimp-prefix/src/dep_Assimp/include/assimp/Hash.h lines 53-63; ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/LICENSE_LGPL_21.txt. Parts are unmodified, joined with "=====" lines.
- **Unicode ConvertUTF**: No SPDX id. See report.md. Text: ios/build/iphoneos/deps/dep_OCCT-prefix/src/dep_OCCT/src/FoundationClasses/TKernel/NCollection/NCollection_UtfIterator.lxx lines 16-36.
- **unordered_dense**: Text: deps_src/ankerl/unordered_dense.h lines 1-27.
- **UTF8-CPP**: Text: ios/build/iphoneos/deps/dep_Assimp-prefix/src/dep_Assimp/contrib/utf8cpp/doc/LICENSE.
- **visvalingam_simplify**: The tree names the source but not its author or licence. Text fetched from the upstream repository on 2027-01-01. Upstream's source does not carry the notice that BSD asks for; showing it in the app fixes that for the app. Text: fetched from upstream: https://raw.githubusercontent.com/shortsleeves/visvalingam_simplify/master/LICENSE.
