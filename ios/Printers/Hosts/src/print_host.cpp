// The part of upstream's PrintHost.cpp that the host classes need. The functions are upstream's own; see CMakeLists.txt.
#include <slic3r/Utils/PrintHost.hpp>

#include <desktop.hpp>

#include <boost/log/trivial.hpp>
#include <boost/property_tree/json_parser.hpp>
#include <boost/property_tree/ptree.hpp>

#include <nlohmann/json.hpp>

#include <sstream>

namespace Slic3r {

PrintHost::~PrintHost() {}

#include "PrintHost.inc"

} // namespace Slic3r
