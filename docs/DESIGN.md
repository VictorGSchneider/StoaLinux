# StoaLinux — Documento de Design

> *"Não é porque as coisas são difíceis que não ousamos; é porque não ousamos que elas são difíceis."* — Sêneca

| | |
|---|---|
| **Status** | Vivo — atualizar a cada decisão estrutural |
| **Última revisão** | 2026-12-16 |
| **Escopo** | Princípios, arquitetura, identidade visual, componentes de UI, decisões e pendências |
| **Não cobre** | Instruções de instalação e lista de keybinds (ver `README.md`) |

---

## 1. Visão

StoaLinux é um ambiente desktop completo para **Arch Linux e CachyOS**, Wayland-only, com um tema escuro unificado inspirado no mundo antigo (mármore, bronze, pergaminho, pedra) e uma família de ferramentas `stoa-*` que substituem a pilha usual de utilitários avulsos.

A tese do projeto: **um sistema construído por subtração** — partir de algo completo e retirar tudo que não justifica o próprio lugar — fica menor, mais calmo e mais fácil de habitar do que um construído por acúmulo.

### 1.1 Para quem

- **Usuário principal:** quem quer um desktop tiling coeso e bonito sem montar tudo do zero, mas sem abrir mão de entender e editar o sistema.
- **Usuário secundário:** quem só quer o tema/dotfiles (`install.sh`) sobre um Arch existente.
- **Não-objetivo:** iniciantes absolutos que esperam um instalador gráfico de distro; servidores; X11.

### 1.2 Princípios de design

| # | Princípio | Na prática |
|---|---|---|
| P1 | **Subtração antes de adição** | Toda feature nova precisa responder "o que ela substitui?". Ex.: `sysmon` do Noctalia substituiu 4 módulos do waybar. |
| P2 | **Dicotomia do controle** | O sistema age sozinho só no que é seguro (snapshots, health check) e pergunta antes de tudo que é irreversível. |
| P3 | **Um lugar para cada coisa** | Configuração passa por `stoa-settings` (`Super+S`); compositor passa por `stoa-wm`; paleta passa por `theme/colors.sh` + `Stoa.json`. |
| P4 | **Escrito uma vez** | Scripts nunca falam direto com `hyprctl`/`niri msg`; usam `scripts/lib/stoa-wm.sh`. |
| P5 | **Legibilidade é inegociável** | Todo texto de UI ≥ 4,5:1 (WCAG AA) contra o pior fundo real, inclusive wallpapers claros. |
| P6 | **Reversível por padrão** | Backups antes de editar (`*.stoa-bak-<data>`), snapshot pacman antes de cada transação, `--apply` explícito em ferramentas destrutivas. |
| P7 | **A filosofia é renderizada, não colada** | Memento Mori, citações no shell, protetor de tela de mármore — elementos funcionais, não decoração. |

---

## 2. Arquitetura

### 2.1 Camadas

```
┌──────────────────────────────────────────────────────────────┐
│  Apps temáticos  Kitty · Zed · Neovim · Brave · Obsidian ... │
├──────────────────────────────────────────────────────────────┤
│  Ferramentas stoa-*   settings · doctor · drive · snapshot … │
│        └── scripts/lib (stoa-wm.sh · stoa-paths.sh · yad)     │
├──────────────────────────────────────────────────────────────┤
│  Shell Noctalia v5   bar · launcher · painéis · lock · notif │
│        └── plugins Luau: stoa-health · stoa-drive ·          │
│            stoa-keybinds · stoa-memento · stoa-predict       │
├──────────────────────────────────────────────────────────────┤
│  Compositor Wayland   Hyprland (Lua, 0.55+)  |  niri (KDL)    │
├──────────────────────────────────────────────────────────────┤
│  Sessão              greetd + greeter Noctalia / tuigreet     │
├──────────────────────────────────────────────────────────────┤
│  Base                Arch / CachyOS · Btrfs + Snapper · Limine│
└──────────────────────────────────────────────────────────────┘
```

### 2.2 Estrutura do repositório

| Caminho | Papel |
|---|---|
| `setup/` | `arch-install.sh` (ISO), `post-install.sh` (sistema existente), habilitadores opcionais (greetd, Limine snapshots, GitHub) |
| `install.sh` | Implanta configs e binários **como symlinks** — `git pull` atualiza ao vivo |
| `config/` | Configs por app (`hypr/`, `niri/`, `noctalia/`, `kitty/`, `nvim/`, `systemd/`…) |
| `theme/` | Paleta central (`colors.sh`), temas por app (GTK, Qt, Zed, Steam…), `noctalia-plugins/`, `shaders/`, hooks pacman |
| `scripts/<domínio>/` | Ferramentas `stoa-*` agrupadas: `desktop`, `health`, `drive`, `system`, `files`, `input`, `packages`, `wallpaper`, `ai`, `localai`, `unsloth`, `tools` |
| `scripts/lib/` | Bibliotecas compartilhadas — único ponto de contato com o compositor |
| `scripts/vendor/` | Cópias read-only de upstreams (BRCS, DFM) para sincronização bidirecional |
| `shell/` | `.zshrc` / `.bashrc` sourceados pelo shell do usuário |
| `tests/` | `run.sh` + verificações de invariantes; o mesmo que a CI roda |
| `stoa.conf` | Preferências do usuário (copiado, não linkado) |

### 2.3 Padrões arquiteturais

- **Symlink, exceto quando o app escreve de volta.** `stoa.conf` e o `settings.json` do OnlyOffice são copiados porque o app gravaria de volta no repo.
- **Front-end fino, lógica no shell.** Plugins Noctalia (`panel.luau`) só declaram UI; a lógica fica em subcomandos não-interativos (`stoa-health.sh`, `stoa-drive.sh`), e os dados vêm como JSON (`stoa-vitals-status`). Isso mantém a lógica testável em bash/python e a UI trocável.
- **Abstração de compositor com degradação explícita.** `stoa_wm_*` retorna não-zero quando o compositor não suporta a operação (niri sem mirror, sem blur); quem chama decide se notifica.
- **Ordem de resolução do compositor:** `$STOA_WM` → sessão em execução → `~/.config/stoa/wm` → binário instalado (Hyprland vence empate).
- **Privilégio mínimo:** leitura de hardware via udisks2 sem root; `pkexec`/`sudo -n` apenas em ações que exigem, e decididas no shell, não na UI.

### 2.4 Qualidade

`bash tests/run.sh` = CI (`.github/workflows/ci.yml`), em três trilhas:

1. **shell** — sintaxe + shellcheck (`--strict`)
2. **data** — JSON / TOML / Lua / Python (ruff) / KDL
3. **stoa** — invariantes do projeto: keybinds mortos, hooks pacman órfãos, integridade de config, dispatch de menus, higiene do repo

---

## 3. Identidade visual

### 3.1 Paleta base (`theme/colors.sh`)

| Grupo | Token | Hex | Origem |
|---|---|---|---|
| Fundo | `STOA_BG_DARK` | `#1a1714` | Obsidiana |
| | `STOA_BG` | `#211e19` | Carvão quente |
| | `STOA_BG_LIGHT` | `#2d2921` | Pedra escura |
| Texto | `STOA_FG` | `#d4cfc4` | Mármore claro |
| | `STOA_FG_DIM` | `#a89f91` | Mármore envelhecido |
| | `STOA_FG_DARK` | `#7a7267` | Pedra polida |
| Acentos | `STOA_BRONZE` | `#c49a5c` | Bronze romano (primário) |
| | `STOA_GOLD` | `#d4a84b` | Ouro imperial |
| | `STOA_PARCHMENT` | `#c4b08a` | Pergaminho |
| | `STOA_OLIVE` | `#8a9a6c` | Folha de louro |
| | `STOA_TERRACOTTA` | `#b36b5a` | Terracota |
| | `STOA_AZURE` | `#5a7a8a` | Azul mediterrâneo |
| | `STOA_STONE` | `#6e6a62` | Pedra |

### 3.2 Tokens semânticos (Noctalia — `config/noctalia/palettes/Stoa.json`)

A paleta base é traduzida para papéis Material-like, nos modos escuro e claro. **Componentes usam apenas papéis, nunca hex.**

| Papel | Escuro | Claro | Uso |
|---|---|---|---|
| `mSurface` | `#211e19` | `#ebe5d9` | Fundo de painéis e cards |
| `mSurfaceVariant` | `#2d2921` | `#d8d0c0` | Cápsulas, campos |
| `mOnSurface` | `#d4cfc4` | `#2d2921` | Texto principal |
| `mOnSurfaceVariant` | `#b6aea2` | `#5a544a` | Rótulos, texto secundário |
| `mPrimary` | `#c49a5c` | `#6e562a` | Ação principal, foco, launcher |
| `mSecondary` | `#93a177` | `#515e3a` | Estado OK, confirmações |
| `mTertiary` | `#d4a84b` | `#715413` | Destaques, avisos leves |
| `mError` | `#c58f81` | `#8a4736` | Erros, severidade alta |
| `mOutline` | `#767269` | `#7b7467` | Bordas, divisores (não-texto) |

### 3.3 Contraste medido (WCAG 2.x, superfície opaca)

| Par | Escuro | Claro | AA texto (4,5) |
|---|---|---|---|
| `onSurface` / `surface` | 10,69 | 11,54 | ✅ |
| `onSurfaceVariant` / `surface` | 7,56 | 5,98 | ✅ |
| `onSurfaceVariant` / `surfaceVariant` | 6,59 | 4,89 | ✅ |
| `primary` / `surface` | 6,43 | 5,53 | ✅ |
| `secondary` / `surface` | 6,01 | 5,56 | ✅ |
| `tertiary` / `surface` | 7,51 | 5,62 | ✅ |
| `error` / `surface` | 6,03 | 5,52 | ✅ |
| `onPrimary` / `primary` | 6,43 | 6,11 | ✅ |
| `onError` / `error` | 6,03 | 6,09 | ✅ |
| `outline` / `surface` | 3,47 | 3,69 | só não-texto (≥ 3) |

**Regra:** `outline`/`outline_variant` nunca carregam texto. Qualquer novo token precisa entrar nesta tabela com ≥ 4,5:1 antes de ser usado em texto.

**Verificado na CI** (`bash tests/run.sh visual`, job `visual`, a cada push): `tests/check_visual_contrast.py` cobre V1 paleta (ambos os modos), V2 card dos painéis sobre o pior wallpaper (escuro: luma #d4d4d4; claro: #0b0b0b — medido na faixa da barra dos 52 wallpapers), V3 papéis de cor existentes e sem hex nos plugins, V4 presets. Exceções ficam na lista `KNOWN` do script, cada uma com motivo; uma exceção que passa a passar também falha, para a lista não envelhecer.

### 3.4 Tipografia

| Uso | Fonte | Notas |
|---|---|---|
| Prosa, UI, barra | **EB Garamond** | Barra: `font_scale 1.2`, peso 600 (Garamond fino some sobre fundo translúcido) |
| Código, terminal | **JetBrains Mono** | |
| Ícones | Colloid-dark · cursores Colloid | |

### 3.5 Forma e profundidade

- **Raio:** barra 12, cards 8.
- **Espaçamento:** cards `padding 10`, `gap 8`; widgets da barra `widget_spacing 6`.
- **Sombra:** `shadow` + `contact_shadow` na barra — dá leitura sobre wallpapers sem precisar de fundo opaco.
- **Translucidez:** a barra é transparente (`background_opacity 0`), flutuante; o contraste vem das cápsulas e cards, nunca do fundo da barra.

### 3.6 Temas suportados

Paleta propagada para Kitty, GTK 3/4, Qt5/6 (qt5ct/qt6ct), Hyprland, niri, Noctalia, Zed, Neovim, Steam, OnlyOffice, Betterbird, Calibre, YACReader. 10 presets (Stoic padrão, Nord, Dracula, Gruvbox, Catppuccin Mocha, Tokyo Night, Solarized Dark, Rose Pine, GitHub Dark, Base16) + editor custom com 11 cores núcleo. *Reset to Stoic* restaura o original.

---

## 4. Componentes de UI

### 4.1 Barra (`[bar.default]`)

```
[ sysmon · clima · ❤ health · mídia ]   [ relógio · tarefas · launcher · workspaces · toolkit ]   [ tray · notif · clipboard · ☁ drive · (rede bt vol brilho bateria) · ⌨ keybinds · sessão ]
```

- Seção **precisa** se chamar `[bar.default]` — outro nome cria uma segunda barra.
- Cápsulas: `fill surface_container`, `foreground on_surface`, `opacity 0.85`, sem borda.
- Grupo `g1` (rede, bluetooth, volume, brilho, bateria) é uma cápsula única com borda 1 px `outline_variant`.
- Launcher usa `primary` (bronze) como único acento permanente da barra.
- Zona morta: scroll = volume, clique do meio = mudo.

### 4.2 Cápsula / pill de plugin

Ícone + badge opcional, **colorido por severidade**:

| Estado | Papel |
|---|---|
| carregando / desconhecido | `on_surface_variant` |
| OK | `on_surface` ou `secondary` |
| atenção | `tertiary` |
| problema | `error` |

### 4.3 Painel anexado (`placement = "attached"`)

Abre ancorado sob o ícone que o acionou, herda a transparência da barra.

**Regra do card:** nenhuma linha de texto fica direto no fundo do painel. Todo grupo vai num card:

```lua
local CARD_FILL = "surface/0.8"   -- radius 8, padding 10, gap 8
```

Por que `surface/0.8` e não o `surface_container/0.35` dos plugins oficiais: os painéis oficiais assentam em fundo opaco, os do Stoa não. Medido contra o wallpaper mais claro em `~/Pictures/Wallpapers` (luma média ~#ababab, p95 ~#d4d4d4): `on_surface` 6,4:1 e `on_surface_variant` 4,6:1 — antes do card era 1,66:1.

Estrutura padrão de um painel:

1. **Cabeçalho** — título + ação de voltar/atualizar (em card)
2. **Visões** — navegação por abas/botões (`goTo*`)
3. **Cards de conteúdo** — rótulo `on_surface_variant` 12 px à esquerda, valor `on_surface` à direita
4. **Ações** — botões; os que pedem privilégio dizem isso no rótulo
5. **Estado vazio** — também em card, com texto que diz o que fazer

### 4.4 Plugins Stoa

| Plugin | Superfícies | Visões / função |
|---|---|---|
| `stoa-health` 1.3 | pill + painel 340×560 | Vitals · Hardware (SMART, memória, CPU, GPUs, painel, bateria, kernel log) · Snapshots (sistema Btrfs + pacotes/configs) · Maintenance |
| `stoa-drive` | pill + painel | Montagens rclone · Folder Sync (bisync) · Accounts |
| `stoa-keybinds` | pill + painel | Cheat sheet dos atalhos (`Super+/`) |
| `stoa-memento` | widget de desktop | Memento Mori — semanas vividas/restantes |
| `stoa-predict` | serviço | Sugestões de palavra/emoji no cursor (`Super+Shift+S`) |

Convenções de plugin: `plugin_api = 9` (closures em `onClick`); settings como `[[setting]]` com `key` e `label_key` obrigatório; textos sempre via `translations/*.json`.

### 4.5 Outras superfícies

- **`stoa-settings`** — 23 painéis; ajustes ao vivo via `hyprctl keyword` só no Hyprland, no niri aponta para `config.kdl`.
- **DFM** (GTK4) — edição de dotfiles com backup versionado e rollback.
- **Diálogos yad** (`scripts/lib/stoa-yad.sh`) — fallback para fluxos ainda não portados para Luau.
- **Screensaver** — mármore vivo via shaders GLSL.
- **Wallpapers** — `stoa-walls`: shaders (padrão, offline) ou SDXL local; a citação é posicionada onde a imagem é mais calma.

---

## 5. Decisões registradas

| Data | Decisão | Alternativas | Motivo |
|---|---|---|---|
| — | Wayland-only | manter fallback Xorg | Caminho de fallback não usado é hábito não examinado (P1) |
| — | Dois compositores atrás de `stoa-wm` | escolher um; dois forks | Usuários dividem-se entre tiling dinâmico e scrollable; uma camada custa menos que dois forks |
| — | Hyprland em Lua (0.55+) | hyprlang | Config programável; `stoa-doctor` avisa versões antigas |
| — | Noctalia v5 como shell | waybar + rofi + mako + swaylock | Um componente no lugar de cinco (P1, P3) |
| — | Plugins: Luau fino + lógica em shell | lógica em Luau | Testável na CI existente; UI substituível |
| — | Configs como symlink | cópia | `git pull` aplica ao vivo; exceções documentadas |
| 2026-12-16 | Cards `surface/0.8` em todos os painéis | `surface_container/0.35` (upstream); barra opaca | Barra transparente é parte da identidade; o card garante AA sobre qualquer wallpaper |
| 2026-12-16 | Cápsulas em `surface_container` | `primary_container` | `primary_container` não existe na paleta Stoa e caía em fallback de baixo contraste |
| 2026-12-16 | `mError` / `mOnError` recalibrados | manter terracota pura | Par original ficava em 2,62:1; agora ~6:1 nos dois modos |
| 2026-12-16 | `mHover` claro `#8a6b35` → `#846733` | manter | `on_hover` sobre `hover` estava em 4,37:1; agora 4,66:1 |
| 2026-12-16 | Checagens visuais só na CI (push em qualquer branch) | git hooks pre-commit/pre-push | Não travar commits locais nem o `stoa-sync`; a CI já é a fonte de verdade de `tests/run.sh` |

---

## 6. Pendências, riscos e próximos passos

### Pendências

- [ ] Commit das correções de contraste dos painéis (health/drive/keybinds, paleta) que estão no checkout principal.
- [ ] Verificar visualmente todas as subpáginas de `stoa-drive` (Folder Sync, Accounts) após os cards.
- [ ] `outline_variant` — definir papel explícito no `Stoa.json` em vez de depender do fallback do Noctalia.
- [x] Teste automatizado de contraste na CI (`tests/check_visual_contrast.py`).
- [ ] Modo claro: card `surface/0.8` sobre wallpaper escuro deixa `on_surface_variant` em ~3,8:1. Opções: card claro com alpha ~0,9, ou `mOnSurfaceVariant` claro mais escuro. Hoje é exceção `KNOWN`.
- [ ] niri em laptop híbrido: `render-drm-device` ainda é manual.
- [ ] Portar fluxos restantes de yad para painéis Luau.

### Riscos

| Risco | Impacto | Mitigação |
|---|---|---|
| API de plugins Noctalia muda entre versões | Painéis quebram | `plugin_api` mínimo declarado; verificar contra o fonte, não a doc |
| Hyprland muda formato de config | Sessão não sobe | Adaptador de versão + `stoa-doctor` no login |
| Wallpapers claros gerados por IA | Contraste da barra cai | Cards opacos 0.8 + sombra; teste de contraste com o p95 de luma |
| Preset de terceiros (Nord, Dracula…) não passa AA | Texto ilegível | Rodar o mesmo teste de contraste em todos os presets |

### Próximos passos sugeridos

1. Resolver a exceção do modo claro (acima) e removê-la de `KNOWN`.
2. Extrair `card()` e a tabela de severidade para um módulo Luau compartilhado entre plugins.
3. Documentar o contrato JSON de `stoa-vitals-status` e `stoa-drive-status` em `docs/`.
