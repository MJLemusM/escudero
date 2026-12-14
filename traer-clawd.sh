#!/bin/zsh
# Opcional: baja las animaciones de Clawd que Escudero puede mostrar en la barra del panel.
#
# No son parte de Escudero: son dibujos de rullerzhou (clawd-on-desk), publicados en
# clawd-touchbar con licencia AGPL-3.0. Este script los baja, con su LICENSE y su NOTICE, a la
# carpeta de datos de Escudero, para tu uso personal. Sin ellos el panel muestra la chispa.
#
#   ./traer-clawd.sh             los deja en ~/Library/Application Support/Botonera/clawd
#   ./traer-clawd.sh <carpeta>   los deja en otra carpeta (para mirarlos antes de usarlos)
set -euo pipefail

REPO="b-barri/clawd-touchbar"
COMMIT="fa51604bc2018a7fa29c70d3e41bc46f8c3c93cf"   # versión fija: los archivos no cambian solos
BASE="https://raw.githubusercontent.com/$REPO/$COMMIT"
DESTINO="${1:-$HOME/Library/Application Support/Botonera/clawd}"

archivos=(
  LICENSE
  NOTICE.md
  Resources/sprites/error/clawd-error.gif
  Resources/sprites/happy/clawd-happy.gif
  Resources/sprites/idle/clawd-bubble.gif
  Resources/sprites/idle/clawd-conducting.gif
  Resources/sprites/idle/clawd-headphones-groove.gif
  Resources/sprites/idle/clawd-idle-reading.gif
  Resources/sprites/notification/clawd-notification.gif
  Resources/sprites/sleeping/clawd-sleeping.gif
  Resources/sprites/thinking/clawd-debugger.gif
  Resources/sprites/thinking/clawd-thinking.gif
  Resources/sprites/waking/clawd-react-double-jump.gif
  Resources/sprites/working/clawd-building.gif
  Resources/sprites/working/clawd-carrying.gif
  Resources/sprites/working/clawd-sweeping.gif
  Resources/sprites/working/clawd-typing.gif
)

TEMPORAL=$(mktemp -d)
trap 'rm -rf "$TEMPORAL"' EXIT

echo "Bajando ${#archivos} archivos de https://github.com/$REPO …"
for ruta in "${archivos[@]}"; do
  curl --fail --silent --show-error --location --proto '=https' --max-filesize 1000000 \
       --output "$TEMPORAL/${ruta:t}" "$BASE/$ruta"
done

# Cada animación tiene que ser de verdad un GIF (Escudero tampoco lee otra cosa).
for f in "$TEMPORAL"/*.gif; do
  if [[ "$(head -c 6 "$f")" != GIF8[79]a ]]; then
    echo "No es un GIF: ${f:t}. No se copió nada." >&2
    exit 1
  fi
done

mkdir -p "$DESTINO"
cp "$TEMPORAL"/* "$DESTINO/"
cat > "$DESTINO/ORIGEN.txt" <<FIN
Animaciones de Clawd copiadas de https://github.com/$REPO (commit $COMMIT), carpeta Resources/sprites, el $(date +%F).
Dibujos originales: https://github.com/rullerzhou-afk/clawd-on-desk (© rullerzhou), licencia AGPL-3.0: ver LICENSE y NOTICE.md.
Solo para uso personal con Escudero; no forman parte de su código.
FIN

echo "Listo: animaciones en $DESTINO"
echo "En el iPhone: toca la chispa (arriba a la izquierda) › Recargar, y elige «Clawd» en «Animación de Claude»."
