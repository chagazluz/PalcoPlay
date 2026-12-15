#!/usr/bin/env bash
# Gera dist/Instalar-PalcoPlay.exe e dist/PalcoPlay-Instalador.zip a partir de app/, bin/ e instalador/.
# Requisitos (Linux): mono-devel (mcs), binutils-mingw-w64-x86-64 (windres), zip.
#   sudo apt-get install -y mono-devel binutils-mingw-w64-x86-64 zip
set -euo pipefail
cd "$(dirname "$0")"

VERSAO="1.0.0.0"          # manter igual ao AssemblyVersion do Instalador.cs
BUILD=build
DIST=dist

for t in mcs x86_64-w64-mingw32-windres cpp zip; do
  command -v "$t" >/dev/null || { echo "Falta: $t (veja o cabeçalho do build.sh)"; exit 1; }
done
for f in mpv.exe vulkan-1.dll yt-dlp.exe deno.exe msvcp140.dll vcruntime140.dll vcruntime140_1.dll; do
  [ -f "bin/$f" ] || { echo "Falta bin/$f (binários de terceiros, ver CLAUDE.md)"; exit 1; }
done

rm -rf "$BUILD"; mkdir -p "$BUILD/pacote/bin" "$DIST"

# 1) Pacote que vai dentro do instalador (caminhos com "/", sem entradas de pasta)
cp app/* "$BUILD/pacote/"
cp bin/* "$BUILD/pacote/bin/"
( cd "$BUILD/pacote" && zip -q -X -D -r ../payload.zip . )

# 2) Recursos Win32: ícone, manifesto (asInvoker + dpiAware) e informações de versão
V4=${VERSAO//./,}
cp instalador/app.manifest "$BUILD/app.manifest"
cp app/PalcoPlay.ico "$BUILD/PalcoPlay.ico"
cat > "$BUILD/recursos.rc" <<EOF
1 ICON "PalcoPlay.ico"
1 24 "app.manifest"
1 VERSIONINFO
FILEVERSION $V4
PRODUCTVERSION $V4
FILEOS 0x4
FILETYPE 0x1
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "041604b0"
    BEGIN
      VALUE "FileDescription", "Instalador do PalcoPlay"
      VALUE "FileVersion", "$VERSAO"
      VALUE "ProductName", "PalcoPlay"
      VALUE "ProductVersion", "$VERSAO"
      VALUE "OriginalFilename", "Instalar-PalcoPlay.exe"
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x0416, 1200
  END
END
EOF
( cd "$BUILD" && x86_64-w64-mingw32-windres --preprocessor=cpp -O res -i recursos.rc -o recursos.res )

# 3) Compila (alvo .NET Framework 4.x, que já vem no Windows 10/11)
mcs -nologo -sdk:4.5 -target:winexe -optimize+ -platform:anycpu \
  -out:"$DIST/Instalar-PalcoPlay.exe" \
  -win32res:"$BUILD/recursos.res" \
  -resource:"$BUILD/payload.zip,payload.zip" \
  -resource:"app/logo.png,logo.png" \
  -r:System.dll -r:System.Core.dll -r:Microsoft.CSharp.dll -r:System.Drawing.dll \
  -r:System.Windows.Forms.dll -r:System.IO.Compression.dll \
  instalador/Instalador.cs

# 4) Zip para distribuir
rm -f "$DIST/PalcoPlay-Instalador.zip"
( cd "$DIST" && cp ../instalador/LEIA-ME.txt . && zip -q -X PalcoPlay-Instalador.zip Instalar-PalcoPlay.exe LEIA-ME.txt && rm LEIA-ME.txt )

ls -la "$DIST"
echo "OK: $DIST/PalcoPlay-Instalador.zip"
