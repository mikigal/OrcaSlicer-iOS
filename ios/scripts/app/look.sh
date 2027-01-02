#!/bin/bash
# Takes pictures of the app on a real device, with the data of the person who uses it, and a report of its state. Nothing is sent to
# a printer. The app has to be installed there, built with DEBUG, and the device has to be unlocked. Ask its owner first.
#
#   look.sh DEVICE_ID BUNDLE_ID STEPS FOLDER     for example: printers,printer,scroll
#
# Steps, in any order, each once: plate, slice, preview, printsheet, close, printers, printer, settings, scroll
source "$(dirname "$0")/common.sh"

(($# == 4)) || die "usage: look.sh DEVICE_ID BUNDLE_ID STEPS FOLDER"
device="$1" app="$2" steps="$3" folder="$4"
mkdir -p "$folder"
rm -f "$folder"/*
xcrun devicectl device process launch --terminate-existing --device "$device" -- "$app" -look "$steps" >/dev/null 2>&1 || die "the app did not start; is the device unlocked?"
copy() { xcrun devicectl device copy from --device "$device" --domain-type appDataContainer --domain-identifier "$app" --source "tmp/Look/$1" --destination "$folder/$1" >/dev/null 2>&1; }
for _ in $(seq 60); do
    perl -e 'select undef, undef, undef, 3'
    copy "done" && break
done
[[ -e "$folder/done" ]] || die "the app did not get to the end"
copy report.txt || true
for step in ${steps//,/ }; do copy "$step.png" || note "no picture of $step"; done
note "Pictures and report: $folder"
