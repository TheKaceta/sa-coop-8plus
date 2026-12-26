(
set -euo pipefail

AUDIT_DIR="$HOME/sacoop-audit"
ORIG_REPO="$AUDIT_DIR/sa-coop-main"
WORK_REPO="$AUDIT_DIR/sa-coop-8plus"
DESKTOP_DIR="$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Área de trabalho")"
OUT_DIR="$DESKTOP_DIR/SA-COOP-8PLUS"
REPORT="$OUT_DIR/RELATORIO_SA_COOP_8PLUS.txt"

echo "[1/7] Verificando dependencias no Nobara Linux..."
MISSING=()
for pkg_cmd in "python3:python3" "git:git" "curl:curl" "tar:tar" "xz:xz"; do
  cmd="${pkg_cmd%%:*}"
  pkg="${pkg_cmd##*:}"
  command -v "$cmd" >/dev/null 2>&1 || MISSING+=("$pkg")
done
if [ ${#MISSING[@]} -gt 0 ]; then
  echo "Instalando pacotes ausentes via dnf: ${MISSING[*]}"
  sudo dnf install -y "${MISSING[@]}"
fi

echo "[2/7] Preparando copia separada de trabalho (preservando o repositorio original)..."
if [ ! -d "$ORIG_REPO/.git" ]; then
  mkdir -p "$AUDIT_DIR"
  git clone https://github.com/Karimov-Akbar/sa-coop.git "$ORIG_REPO"
fi
rm -rf "$WORK_REPO"
git clone --local "$ORIG_REPO" "$WORK_REPO"
cd "$WORK_REPO"

echo "[3/7] Aplicando suporte de compilacao Linux (PR #224)..."
if [ ! -f "$AUDIT_DIR/pr224_linux.patch" ]; then
  curl -fsSL https://patch-diff.githubusercontent.com/raw/Karimov-Akbar/sa-coop/pull/224.patch -o "$AUDIT_DIR/pr224_linux.patch"
fi
git apply --include="tools/build.py" --include="tools/get-toolchain.sh" --include="tools/install-linux.sh" "$AUDIT_DIR/pr224_linux.patch"
chmod +x tools/get-toolchain.sh tools/install-linux.sh

echo "[4/7] Baixando toolchain llvm-mingw (i686-w64-mingw32)..."
if [ -d "$ORIG_REPO/toolchain/llvm-mingw" ] && [ ! -e "$WORK_REPO/toolchain/llvm-mingw" ]; then
  mkdir -p "$WORK_REPO/toolchain"
  ln -s "$ORIG_REPO/toolchain/llvm-mingw" "$WORK_REPO/toolchain/llvm-mingw"
fi
./tools/get-toolchain.sh

echo "[5/7] Aplicando correcoes auditadas para suporte a 8-15 jogadores..."
python3 - <<'PYEOF'
import re
from pathlib import Path

def patch_file(rel: str, replacements: list[tuple[str, str]]):
    p = Path(rel)
    text = p.read_text(encoding="utf-8")
    for old, new in replacements:
        assert old in text, f"Trecho esperado nao encontrado em {rel}:\n{old}"
        assert text.count(old) == 1, f"Trecho ambiguo em {rel}:\n{old}"
        text = text.replace(old, new, 1)
    p.write_text(text, encoding="utf-8")
    print(f"  patched: {rel}")

# 1. Protocolo: elevar limite para 15 jogadores (teto real de 4 bits para dono nos NetIDs 1..15)
patch_file("src/common/api/protocol/Protocol.h", [
    (
        "constexpr int kMaxPlayers = 4;  // the host chooses 2 to 4 creating the game (the copies take turns in CWorld::Players[1])",
        "constexpr int kMaxPlayers = 15;  // 4-bit owner field in net ids allows 1..15 (ids 0..14); copies take turns in CWorld::Players[1]"
    ),
])

# 2. Versao de protocolo: incrementar para evitar conexao silenciosa de clientes 0.3.6.1 (4 jogadores)
patch_file("src/common/config/version/Version.h", [
    (
        "constexpr uint32_t kProtocolVersion = 68;  // 68: the key exchange and the sealing of the game (api/net/Kex.h)",
        "constexpr uint32_t kProtocolVersion = 69;  // 69: 8-15 player build (incompatible with 4-player protocol 68)"
    ),
])

# 3. Garagens: remover trava estatica de 4 jogadores e inicializar todos os slots com DOOR_NONE
patch_file("src/client/features/garages/Garages.cpp", [
    (
        "    uint8_t their[proto::kMaxPlayers] = {DOOR_NONE, DOOR_NONE, DOOR_NONE, DOOR_NONE};\n"
        "    static_assert(proto::kMaxPlayers == 4, \"their's initialiser names each player\");",
        "    uint8_t their[proto::kMaxPlayers];\n"
        "    Door() { std::fill(std::begin(their), std::end(their), (uint8_t)DOOR_NONE); }"
    ),
])

# 4. Launcher HostPage: usar proto::kMaxPlayers em vez de 4 fixo
patch_file("src/launcher/pages/host/HostPage.cpp", [
    (
        "#include \"common/api/lobby/Lobby.h\"",
        "#include \"common/api/lobby/Lobby.h\"\n#include \"common/api/protocol/Protocol.h\""
    ),
    (
        "        int players = std::clamp(coopcfg::GetInt(\"connect\", \"max_players\", 2), 2, 4);",
        "        int players = std::clamp(coopcfg::GetInt(\"connect\", \"max_players\", 2), 2, proto::kMaxPlayers);"
    ),
    (
        "        if (int c = ui.Row(labels[1], values[1], x, top + h, w)) coopcfg::SetInt(\"connect\", \"max_players\", (players - 2 + (c == -1 ? 2 : 1)) % 3 + 2);",
        "        if (int c = ui.Row(labels[1], values[1], x, top + h, w)) {\n"
        "            int n = proto::kMaxPlayers - 1;\n"
        "            coopcfg::SetInt(\"connect\", \"max_players\", 2 + (players - 2 + (c == -1 ? n - 1 : 1)) % n);\n"
        "        }"
    ),
])

# 5. SteamWay: alinhar limite com proto::kMaxPlayers
patch_file("src/client/shared/lib/steam/SteamWay.cpp", [
    (
        "#include \"common/lib/log/Log.h\"",
        "#include \"common/api/protocol/Protocol.h\"\n#include \"common/lib/log/Log.h\""
    ),
    (
        "constexpr size_t kMaxPlayers = 8;",
        "constexpr size_t kMaxPlayers = (size_t)proto::kMaxPlayers;"
    ),
])

# 6. Lobby: permitir partidas publicas com ate proto::kMaxPlayers jogadores
lobby_path = Path("src/common/api/lobby/Lobby.cpp")
lobby_text = lobby_path.read_text(encoding="utf-8")
old_lobby = "    if (g.max < 2 || g.max > 4 || g.players < 1 || g.players > g.max) return false;"
assert old_lobby in lobby_text, "Trecho esperado nao encontrado em Lobby.cpp"
lobby_text = re.sub(r'^(#include\b)', '#include "common/api/protocol/Protocol.h"\n\\1', lobby_text, count=1, flags=re.M)
lobby_text = lobby_text.replace(old_lobby, "    if (g.max < 2 || g.max > proto::kMaxPlayers || g.players < 1 || g.players > g.max) return false;", 1)
lobby_path.write_text(lobby_text, encoding="utf-8")
print("  patched: src/common/api/lobby/Lobby.cpp")

# 7. PartnerSide: preservar posicoes de 2-4 jogadores e distribuir em aneis para rank >= 3
patch_file("src/client/entities/player/Players.cpp", [
    (
        "CVector PartnerSide(float heading, uint8_t id, float apart, uint8_t leader) {\n"
        "    int rank = PlaceRank(id, leader);\n"
        "    float a = heading + (rank == 1 ? 3.14159265f : rank >= 2 ? -1.5707963f : 0.0f);\n"
        "    return CVector{std::cos(a), std::sin(a), 0.0f} * apart;\n"
        "}",
        "CVector PartnerSide(float heading, uint8_t id, float apart, uint8_t leader) {\n"
        "    int rank = PlaceRank(id, leader);\n"
        "    if (rank < 3) {\n"
        "        float a = heading + (rank == 1 ? 3.14159265f : rank == 2 ? -1.5707963f : 0.0f);\n"
        "        return CVector{std::cos(a), std::sin(a), 0.0f} * apart;\n"
        "    }\n"
        "    int ring = (rank - 3) / 6;\n"
        "    int slot = (rank - 3) % 6;\n"
        "    float a = heading + 1.5707963f + (float)slot * 1.04719755f;\n"
        "    return CVector{std::cos(a), std::sin(a), 0.0f} * (apart * (1.35f + 0.65f * (float)ring));\n"
        "}"
    ),
])

# 8. ScenePartner::ForRank: proteger bounds de seat[2] e evitar empilhamento de rank >= 3
patch_file("src/client/features/story/cutscene-partner/ScenePartner.cpp", [
    (
        "    if (s.pose == POSE_CAR) {\n"
        "        if (s.rank <= s.seats) {\n"
        "            s.ground = s.seat[s.rank - 1];\n"
        "            return s;\n"
        "        }\n"
        "        CEntity* cj = CutsceneCj();\n"
        "        s.pose = POSE_HIDDEN, s.act = 0;  // no seat left\n"
        "        s.ground = cj ? cj->GetPosition() : CVector{};\n"
        "        return s;\n"
        "    }\n"
        "    if (s.pose == POSE_WALK) {\n"
        "        s.act = (uint8_t)((s.act + s.rank) % 3);  // another side of CJ\n"
        "        return s;\n"
        "    }\n"
        "    // a step along what the first one stands at, the next to its other side\n"
        "    CVector along = CVector{std::cos(s.heading), std::sin(s.heading), 0.0f} * (s.rank == 1 ? 0.9f : -0.9f);\n"
        "    s.ground = s.ground + along, s.via = s.via + along;",
        "    if (s.pose == POSE_CAR) {\n"
        "        if (s.rank <= s.seats && s.rank <= sizeof(s.seat) / sizeof(s.seat[0])) {\n"
        "            s.ground = s.seat[s.rank - 1];\n"
        "            return s;\n"
        "        }\n"
        "        CEntity* cj = CutsceneCj();\n"
        "        s.pose = POSE_HIDDEN, s.act = 0;  // no seat left\n"
        "        s.ground = cj ? cj->GetPosition() : CVector{};\n"
        "        return s;\n"
        "    }\n"
        "    if (s.pose == POSE_WALK) {\n"
        "        s.act = (uint8_t)((s.act + s.rank) % 3);  // another side of CJ\n"
        "        return s;\n"
        "    }\n"
        "    // a step along what the first one stands at, the next to its other side; ranks >= 3 step outward\n"
        "    float dir = (s.rank & 1) ? 1.0f : -1.0f;\n"
        "    float step = 0.9f * (float)((s.rank + 1) / 2);\n"
        "    CVector along = CVector{std::cos(s.heading), std::sin(s.heading), 0.0f} * (dir * step);\n"
        "    s.ground = s.ground + along, s.via = s.via + along;"
    ),
])

# 9. Comentarios descritivos (fora de TR())
patch_file("src/client/shared/config/Config.h", [
    ("int maxPlayers = 2;           // host: how many play, 2 to 4", "int maxPlayers = 2;           // host: how many play, 2 to 15"),
])
patch_file("src/server/app/entry/main.cpp", [
    ("\"; Сколько игроков в игре: от 2 до 4.\\r\\n\"", "\"; Сколько игроков в игре: от 2 до 15.\\r\\n\""),
])
PYEOF

echo "[6/7] Executando validacoes (FSD, i18n) e compilando package dist..."
FSD_OUT=$(python3 tools/fsd_check.py)
echo "$FSD_OUT"
I18N_OUT=$(python3 tools/i18n_check.py && echo "i18n check: ok")
echo "$I18N_OUT"
python3 tools/build.py dist

echo "[7/7] Exportando binarios finais e gerando relatorio TXT..."
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
cp -a dist/SA-COOP/. "$OUT_DIR/"
cp -a dist/SA-COOP.zip "$OUT_DIR/SA-COOP-8PLUS.zip"
cp -a tools/install-linux.sh "$OUT_DIR/install-linux.sh"

{
  echo "========================================================================"
  echo "RELATORIO TECNICO - SA:COOP 8+ JOGADORES (NOBARA LINUX CROSS-BUILD)"
  echo "========================================================================"
  echo "Data: $(date -Is)"
  echo "Commit base: $(git log -1 --oneline)"
  echo "Limite configurado (proto::kMaxPlayers): 15 jogadores (IDs 0..14)"
  echo "Protocolo: 69 (separado do protocolo 68 de 4 jogadores)"
  echo "Destino: $OUT_DIR"
  echo ""
  echo "1. ARQUIVOS MODIFICADOS"
  echo "-----------------------"
  git status --short
  echo ""
  echo "2. ALTERACOES REALIZADAS"
  echo "------------------------"
  echo "- src/common/api/protocol/Protocol.h: kMaxPlayers elevado de 4 para 15 (teto de 4 bits nos NetIDs)."
  echo "- src/common/config/version/Version.h: kProtocolVersion elevado de 68 para 69."
  echo "- src/client/features/garages/Garages.cpp: removido static_assert(kMaxPlayers == 4) e inicializado array their[] com DOOR_NONE."
  echo "- src/launcher/pages/host/HostPage.cpp: limite do seletor atualizado de 4 para proto::kMaxPlayers."
  echo "- src/client/shared/lib/steam/SteamWay.cpp: kMaxPlayers alinhado com proto::kMaxPlayers."
  echo "- src/common/api/lobby/Lobby.cpp: filtro g.max atualizado de 4 para proto::kMaxPlayers."
  echo "- src/client/entities/player/Players.cpp: PartnerSide() distribuido em aneis para rank >= 3."
  echo "- src/client/features/story/cutscene-partner/ScenePartner.cpp: checagem de limites em seat[2] e escalonamento para rank >= 3."
  echo "- tools/build.py, tools/get-toolchain.sh, tools/install-linux.sh: suporte a cross-compile no Linux (PR #224)."
  echo "- Executavel original gta_sa.exe: NAO modificado nem recompilado."
  echo ""
  echo "3. DEPENDENCIAS E AMBIENTE"
  echo "--------------------------"
  grep -E "^(NAME|VERSION)=" /etc/os-release || true
  echo "Toolchain: llvm-mingw-20261006-ucrt-ubuntu-22.04-x86_64"
  echo "Python: $(python3 --version)"
  echo "Wine: $(wine --version 2>/dev/null || echo nao encontrado)"
  echo ""
  echo "4. RESULTADOS DE VALIDACAO E COMPILACAO"
  echo "---------------------------------------"
  echo "$FSD_OUT"
  echo "$I18N_OUT"
  echo "python3 tools/build.py dist: SUCESSO"
  echo "Testes automatizados multiplayer: nao inclusos no repositorio publico (docs/ARCHITECTURE.md)."
  echo ""
  echo "5. SHA-256 DOS BINARIOS GERADOS"
  echo "------------------------------"
  (cd "$OUT_DIR" && sha256sum SA-COOP.exe coop.asi coop/coop-server.exe coop/loader/vorbisFile.dll SA-COOP-8PLUS.zip)
  echo ""
  echo "6. LIMITACOES CONHECIDAS"
  echo "------------------------"
  echo "- Maximo estrutural de 15 jogadores devido a codificacao ((MyId() + 1) << 12) em uint16_t em Vehicles.cpp, Peds.cpp e Fire.cpp."
  echo "- Incompativel com clientes oficiais 0.3.6.1 (protocolo 68): todos os participantes devem usar esta compilacao."
  echo "- Veiculos mantem o limite fisico de assentos do modelo no GTA SA (excedentes geram veiculo proprio em FollowHost)."
  echo "- Em cutscenes POSE_CAR apenas 2 parceiros extras possuem seat[] definido; os demais ficam ocultos com seguranca durante a cena."
  echo "- Trafego de relay e uso de CPU crescem em O(N^2); recomenda-se testar em rede real com 8+ clientes via Wine/Windows."
  echo ""
  echo "7. DIFF COMPLETO"
  echo "----------------"
  git diff
} > "$REPORT"

echo "========================================================================"
echo "SUCESSO! Binarios e relatorio em: $OUT_DIR"
echo "========================================================================"
)
