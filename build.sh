#!/bin/bash
# Usage: bash build.sh [full version]. Needs mono (apt install mono-mcs mono-devel).
set -e
cd "$(dirname "$0")"; mkdir -p out
V=${1:-$(cat VERSION).0}
printf '[assembly: System.Reflection.AssemblyVersion("%s.0")]\n[assembly: System.Reflection.AssemblyFileVersion("%s.0")]\n' "$V" "$V" > src/Version.cs
mcs -sdk:4.7.2 -langversion:7 -target:winexe -platform:x64 -optimize+ -win32icon:dictator.ico -out:out/Dictator.exe \
 -r:System.dll,System.Core.dll,System.Drawing.dll,System.Windows.Forms.dll,System.Net.Http.dll,System.Web.Extensions.dll,System.Security.dll,Accessibility.dll src/*.cs
printf '{"version":"%s","sha256":"%s"}\n' "$V.0" "$(sha256sum out/Dictator.exe | cut -d' ' -f1)" > out/version.json
