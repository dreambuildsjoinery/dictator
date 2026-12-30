#!/bin/bash
set -e
cd "$(dirname "$0")/.."
mcs -sdk:4.7.2 -langversion:7 -main:Tests -out:out/Tests.exe -r:System.dll,System.Core.dll,System.Drawing.dll,System.Windows.Forms.dll,System.Net.Http.dll,System.Web.Extensions.dll,System.Security.dll,Accessibility.dll src/*.cs tests/Tests.cs
mono out/Tests.exe
