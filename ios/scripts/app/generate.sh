#!/bin/bash
# Generates ios/SlicerApp.xcodeproj from ios/project.yml. Open it in Xcode afterwards if you like.
source "$(dirname "$0")/common.sh"

generate_project
note "Generated $PROJECT"
