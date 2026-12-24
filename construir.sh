#!/bin/zsh
# Compila Escudero y lo instala en ~/Applications/Botonera.app.
#
# Escudero se llamaba «Botonera». El archivo, el identificador (local.botonera) y la carpeta de
# datos siguen con el nombre viejo: de ellos dependen los permisos de macOS, el ítem de inicio,
# el certificado y los iPhones emparejados. El nombre que se ve sale de Recursos/es.lproj y en.lproj.
#
#   ./construir.sh               compila, firma, instala y copia el panel y los botones
#   ./construir.sh recursos      solo copia el panel y los botones, sin recompilar
#   ./construir.sh sin-instalar  compila y firma, pero no instala (para probar)
#   ./construir.sh certificado   crea, una sola vez, el certificado de firma local
#   ./construir.sh icono         vuelve a dibujar el ícono del Mac y el del iPhone (Icono/icono.swift)
#   ./construir.sh descargable   arma la versión para descargar (Apple silicon e Intel) en lanzamiento/
#
# Con el certificado local macOS reconoce la app como la misma después de cada
# recompilación y no vuelve a pedir el permiso de Accesibilidad. El certificado vive en
# un llavero aparte, solo para esto (~/Library/Keychains/botonera-firma.keychain-db):
# no toca el llavero de inicio de sesión ni pide tu contraseña. Su clave, al azar, queda
# en ~/Library/Application Support/Botonera/firma.clave (solo tu usuario la puede leer).
# Las versiones para descargar también se firman con él: si lo borras, quienes las usen tendrán
# que volver a dar los permisos al actualizar.
# Para borrarlo: security delete-keychain ~/Library/Keychains/botonera-firma.keychain-db
set -euo pipefail
cd "${0:A:h}"

DATOS="$HOME/Library/Application Support/Botonera"
DESTINO="$HOME/Applications/Botonera.app"
FIRMA="Botonera (firma local)"
LLAVERO="$HOME/Library/Keychains/botonera-firma.keychain-db"
CLAVE="$DATOS/firma.clave"
# La versión mínima de macOS (la misma que LSMinimumSystemVersion en Info.plist) y el procesador
# de este Mac: arm64 (Apple silicon) o x86_64 (Intel).
MINIMO="14.0"
OBJETIVO="$(uname -m)-apple-macos$MINIMO"

TEMPORAL=""
LLAVERO_A_MEDIAS=0
limpiar() {
  if [[ -n "$TEMPORAL" ]]; then rm -rf "$TEMPORAL"; fi
  if (( LLAVERO_A_MEDIAS )); then security delete-keychain "$LLAVERO" 2>/dev/null || true; fi
}
trap limpiar EXIT

copiar_recursos() {
  mkdir -p "$DATOS"
  chmod 700 "$DATOS"
  cp Recursos/panel.html Recursos/cifrado.html Recursos/botones.json "$DATOS/"
  echo "Panel y botones copiados a: $DATOS"
}

crear_certificado() {
  if [[ -e "$LLAVERO" ]]; then
    echo "El certificado ya existe: $LLAVERO"
    return 0
  fi
  mkdir -p "$DATOS"
  chmod 700 "$DATOS"
  TEMPORAL=$(mktemp -d)
  chmod 700 "$TEMPORAL"
  local clave_p12 clave_llavero
  clave_p12=$(/usr/bin/openssl rand -hex 16)
  clave_llavero=$(/usr/bin/openssl rand -hex 24)
  cat > "$TEMPORAL/cert.cnf" <<'FIN'
[req]
distinguished_name = dn
prompt = no
[dn]
CN = Botonera (firma local)
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
FIN
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
    -config "$TEMPORAL/cert.cnf" -extensions ext \
    -keyout "$TEMPORAL/clave.pem" -out "$TEMPORAL/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$TEMPORAL/clave.pem" -in "$TEMPORAL/cert.pem" \
    -name "$FIRMA" -out "$TEMPORAL/firma.p12" -passout "pass:$clave_p12"

  # create-keychain agrega el llavero nuevo a la lista de búsqueda; se deja la lista como
  # estaba, para que ninguna app te pida la clave de este llavero.
  local -a lista
  lista=("${(@f)$(security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')}")
  if (( ${#lista} == 0 )) || [[ -z "${lista[1]}" ]]; then
    echo "No pude leer la lista de llaveros; no se creó nada." >&2
    return 1
  fi
  LLAVERO_A_MEDIAS=1
  security create-keychain -p "$clave_llavero" "$LLAVERO"
  security list-keychains -d user -s "${lista[@]}"
  security unlock-keychain -p "$clave_llavero" "$LLAVERO"
  security import "$TEMPORAL/firma.p12" -k "$LLAVERO" -P "$clave_p12" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$clave_llavero" "$LLAVERO" >/dev/null
  security lock-keychain "$LLAVERO"
  (umask 077; print -r -- "$clave_llavero" > "$CLAVE")
  LLAVERO_A_MEDIAS=0
  echo "Certificado creado: $FIRMA"
  echo "  llavero: $LLAVERO"
}

hacer_icono() {
  local obra="$HOME/Library/Caches/local.botonera"
  mkdir -p "$obra"
  swiftc -swift-version 5 -O -target "$OBJETIVO" -o "$obra/icono" Icono/icono.swift
  TEMPORAL=$(mktemp -d)
  "$obra/icono" "$TEMPORAL/AppIcon.iconset" Recursos/icono-iphone.png
  iconutil -c icns -o Recursos/AppIcon.icns "$TEMPORAL/AppIcon.iconset"
  echo "Íconos listos: Recursos/AppIcon.icns y Recursos/icono-iphone.png"
}

firmar() {
  if [[ -f "$LLAVERO" && -f "$CLAVE" ]]; then
    security unlock-keychain -p "$(<"$CLAVE")" "$LLAVERO"
    codesign --force --keychain "$LLAVERO" --sign "$FIRMA" --identifier local.botonera "$1" || {
      security lock-keychain "$LLAVERO"; return 1; }
    security lock-keychain "$LLAVERO"
  else
    echo "Aviso: sin certificado local la firma es ad hoc y macOS pedirá de nuevo Accesibilidad."
    echo "       Créalo una vez con: ./construir.sh certificado"
    codesign --force --sign - --identifier local.botonera "$1"
  fi
}

# Copia al paquete .app lo que acompaña al ejecutable: Info.plist, el panel, los botones, los
# íconos, el nombre que se ve (es.lproj y en.lproj) y la licencia.
copiar_al_paquete() {
  cp Info.plist "$1/Contents/Info.plist"
  cp Recursos/panel.html Recursos/cifrado.html Recursos/botones.json "$1/Contents/Resources/"
  cp -X Recursos/AppIcon.icns Recursos/icono-iphone.png "$1/Contents/Resources/"
  cp -R -X Recursos/es.lproj Recursos/en.lproj "$1/Contents/Resources/"
  cp -X LICENSE "$1/Contents/Resources/LICENSE.txt"
}

# La versión para descargar desde GitHub: un solo ejecutable para Apple silicon e Intel, firmado
# con el certificado local, en lanzamiento/Escudero-<versión>.zip con su huella SHA-256. No instala
# nada. Cada versión debe firmarse con el mismo certificado: así macOS reconoce la nueva como la
# misma app y conserva sus permisos. Sin la notarización de Apple, que exige la cuenta pagada de
# desarrollador, macOS la bloquea la primera vez y se abre desde Configuración del Sistema ›
# Privacidad y seguridad › «Abrir de todos modos» (ver el README).
armar_descargable() {
  if [[ ! -f "$LLAVERO" || ! -f "$CLAVE" ]]; then
    echo "La versión para descargar se firma con el certificado local. Créalo una vez con:" >&2
    echo "  ./construir.sh certificado" >&2
    return 1
  fi
  if [[ -n "$(git status --porcelain -- Fuentes Recursos Info.plist LICENSE 2>/dev/null || true)" ]]; then
    echo "Ojo: Fuentes, Recursos, Info.plist o LICENSE tienen cambios sin commit." >&2
  fi
  local version obra app zip arq
  version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
  obra="$HOME/Library/Caches/local.botonera/descargable"
  app="$obra/Botonera.app"
  rm -rf "$obra"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  for arq in arm64 x86_64; do
    echo "Compilando para $arq…"
    swiftc -swift-version 5 -O -target "$arq-apple-macos$MINIMO" -o "$obra/Botonera-$arq" Fuentes/*.swift
  done
  lipo -create -output "$app/Contents/MacOS/Botonera" "$obra/Botonera-arm64" "$obra/Botonera-x86_64"
  rm -f "$obra/Botonera-arm64" "$obra/Botonera-x86_64"
  copiar_al_paquete "$app"
  firmar "$app"
  codesign --verify --strict "$app"
  mkdir -p lanzamiento
  zip="lanzamiento/Escudero-$version.zip"
  rm -f "$zip" "$zip.sha256"
  # Sin atributos extendidos ni marca de cuarentena: el zip lleva solo el paquete firmado.
  ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$zip"
  (cd lanzamiento && shasum -a 256 "Escudero-$version.zip" > "Escudero-$version.zip.sha256")
  echo "Versión para descargar: $zip ($(lipo -archs "$app/Contents/MacOS/Botonera"))"
  echo "  SHA-256: $(cut -d' ' -f1 "$zip.sha256")"
}

case "${1:-}" in
  recursos) copiar_recursos; exit 0 ;;
  certificado) crear_certificado; exit 0 ;;
  icono) hacer_icono; exit 0 ;;
  descargable) armar_descargable; exit 0 ;;
esac

# Se arma fuera de Documentos: iCloud Drive marca las carpetas de ahí y codesign las rechaza.
OBRA="$HOME/Library/Caches/local.botonera"
APP="$OBRA/Botonera.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -swift-version 5 -O -target "$OBJETIVO" \
  -o "$APP/Contents/MacOS/Botonera" Fuentes/*.swift
copiar_al_paquete "$APP"
firmar "$APP"

if [[ "${1:-}" != "sin-instalar" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$DESTINO"
  ditto "$APP" "$DESTINO"
  echo "Instalada en: $DESTINO"
  copiar_recursos
fi
echo "Compilada: $APP"
