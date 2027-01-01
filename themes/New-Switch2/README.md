# V168 自定义 Switch 主题（基于 New Switch 2）

本仓库专门用于修改我们 V168（ROCKNIX）上的 Switch 风格主界面主题，基于
[amaro-netto/Batocera_Switch_Thema_2](https://github.com/amaro-netto/Batocera_Switch_Thema_2)（CC0 协议）修改，原版权声明保留。

## V168 分工说明（重要）

本主题只随 V168 的定制 EmulationStation（`rocknix/prebuilt/emulationstation`，补丁在 `es-custom` 分支）生效原生 Switch 界面：

- 首页（HOS 深浅色软件横排、右上单圈外头像、青色选中标题在封面上方、右下圆图标与 `+ 选项`/`A 开始`）、游戏 5×2 方形封面网格列表（`+ 选项`/`B 返回`/`A 启动`）、
  自绘 Switch 电源菜单（双配色）由定制 ES 的 C++ 直接绘制，触发标记是 `_inc/components/system.xml` 里的 `<image name="swbar1" ...>`。
  因此 `system.xml` 里**不要**再加额外的静态 extra（`extra="static"`），否则会和 C++ 自绘画面叠在一起。
  C++ 自绘首页只白名单渲染 `common.xml` 里的 **3 个**顶栏/背景静态元素：
  - `s2-bg`（纯平背景色）
  - `s2-avatar`（左上角纯圆形头像，**不加** `s2-avatar-ring` 灰圈、不显示用户名）
  - `s2-status`（右上横排 `stackpanel`：时钟 `s2-clock`、Wi-Fi `s2-network`、电量文字 `s2-battery-text`、横向电池 `s2-battery-icon`）
  （切勿把 `batteryIcon`/`networkIcon` 拆成独立顶层 `extra` 元素，否则 ES 会报 `mismatched theme type` 警告且不绘制；放在 `s2-status` 容器里子元素按各自类型正常加载。）
- **深/浅配色同步**：共用色板在 ES 侧 `es-core/src/utils/SwitchTheme.h`（`SwitchUI::active()` 判断 `ThemeSet == "New-Switch2"`，`SwitchUI::light()` 读取 `subset.color-scheme == "light"`），与「用户界面设置 → 主题配置 → 配色方案」（深色 `dark` / 浅色 `light`）完全同步；主题 `_inc/config/colors.xml` 同步对应背景/卡片/文字/选中色。
- **九宫格 9-slice 素材约定（踩坑记录，必须遵守）**：
  - `_inc/ui/hos-card.png` / `hos-frame.png`：96×96、外圆角 R=20、描边 5px 的圆角卡片与空心青框九宫格（菜单选中框、定制页行/按钮、弹窗与弹窗按钮、`ComponentList` 选中卡）。
  - `_inc/ui/hos-sq-card.png` / `hos-sq-frame.png`：64×64、小圆角 R=10、描边 4px 的近方形软件封面卡与选中青框九宫格（Switch HOS 封面小圆角特征）。
  - **`NinePatchComponent` 直接 `setSize(w,h)` + `setPosition(x,y)`，不要用 `fitTo`**（`fitTo` 会额外加 `2*cornerSize` 和内边距偏移导致尺寸/位置偏移）。
  - **圆角九宫格素材绝不能配 `cornerSize(0,0)`**：那样四角圆弧会被拉扁并挤到屏幕四个外角形成黑色月牙纹！全屏纯平底色请用 1×1 的 `pixel.png` 配 `cornerSize(0,0)`（OSK 键盘底色曾因这个配错出现四角黑弧，现已改 `pixel.png` 修好）。
  - `_inc/icons/plus-badge.svg`：白色圆底 `+` 徽章（`fill-rule="evenodd"` 镂空），供底部帮助提示 `HelpPrompt("+", "选项", ...)` 显示与深浅色一致的圆徽章。
  - `_inc/icons/battery-icon-{0,25,50,75,100,charging}.svg`：横向圆角电量图标（`viewBox 0 0 48 26`，`charging` 内置闪电符号），替换上游竖电池素材。
- 菜单与字体：`_inc/components/common.xml` 的 `menu` / `helpsystem` 以及顶栏文字统一用
  `/usr/share/fonts/truetype/noto-cjk/NotoSansCJKsc-Regular.otf`（中英同字体，避免 Nunito 与中文回退字形基线不一）；主色为 Switch 蓝青 `#00C3E3`。
  右上角的**手柄活动图标**（ES `Window` 层的 `controllerActivity`，来自 `common.xml` `<view name="screen">`）在 V168 的 Switch 风格 UI 里不需要，已用 `<visible>false</visible>` 隐藏；网格右上角翻页箭头用与设置行一致的 Switch chevron 图标（`resources/arrow.svg`，由 C++ 绘制，不在主题里）。
  首页默认关闭主题自带光晕动画与界面转场动画（`options.xml` 中 `animated-bg` / `animations` 默认 `no`，对应两个选项 XML 已清空动画元素），贴合官方 Switch HOS 纯平静态观感。

## 目录里是什么

- `theme.xml`：主题入口，声明了 `defaultView` 和各个 `<include>`。
- `_inc/components/system.xml`：Switch 首页开关标记 `swbar1` 与 ES 内部基础机种元素（首页本体由 C++ 自绘）。
- `_inc/views/`：`gamecarousel` / `grid` / `basic` / `detailed` 等视图 XML（New-Switch2 下游戏列表由 C++ 自绘网格，切到其它主题才用原视图）。
- `_inc/components/common.xml`：背景渐变、左上角头像与用户名、右上角时钟/Wi-Fi/电量（`s2-status`）、底部帮助提示（`help`）和 Switch 全屏菜单配色字体。
- `_inc/config/options.xml`、`colors.xml`、`layout.xml`：主题选项、颜色、尺寸（顶栏头像变量仍来自 `layout.xml`）。
- `_inc/bar/`、`_inc/ui/`：C++ 首页/网格直接读取的图标与素材。底栏圆图标现用官方 Switch 彩色线稿风的 **`s2bar0.svg`～`s2bar6.svg`**（红爱心、绿 Wi-Fi、蓝手柄、橙放大镜、青扳手为自带彩色 stroke 的 SVG；齿轮 `s2bar5.svg`、电源 `s2bar6.svg` 为纯白 fill/stroke 由 C++ 按深浅色 tint 成 `#6E7878`/`#DCDCDC`），圆底用矢量抗锯齿圆 `_inc/bar/s2-circle.svg`（160×160 纯白圆配线性过滤 `setIsLinear`）按 `#FFFFFF`（浅）/`#505050`（深）tint；左下角掌机轮廓小图标用 `_inc/icons/console-outline.svg`（白色 stroke，按 `text` 色 tint）。另有圆底 `circle.png`、圆角卡片底、选中描边、胶囊按钮与音效素材。
- `_inc/avatars/profile0.svg`～`profile5.svg`：**V168 原创的 6 款「用户（合集=模拟器）」圆形头像**（圆底+白色扁平插画：橙街机摇杆、绿手柄、蓝掌机、紫卡带、红五角星、黄奖杯；画布四角透明天然成圆头像）。首页左上只显示 1 个当前选中模拟器用户账号的头像，点它进「切换合集」页（顶部有搜索过滤）换用户后头像随之切换；不要把它们加进 `system.xml` 的静态 extra，顶栏头像由定制 ES C++ 绘制（白名单只渲染 `s2-bg`、`s2-status`）。
- `_inc/lang/strings.xml`：主题里显示的文字（默认 `<variables>` 块就是中文界面看到的文字）。

## 不用刷机，直接同步到手机看效果

手机连上家里 2.4G Wi-Fi 后（例如 IP 为 `192.168.1.16`），在本仓库目录执行：

```bash
# 本地先打成 tar 文件再 scp（不要 ssh 'tar xf -' 管道，之前出现 short read 导致主题目录变空黑屏）
tar cf /tmp/ns2-theme.tar --exclude='.git' --exclude='tools' --exclude='docs' .
scp /tmp/ns2-theme.tar root@192.168.1.16:/tmp/ns2-theme.tar

# 手机上先解到临时目录核对文件数（>200）再原子替换；rm -f 只删软链本身，遇到实体目录用 mv 挪走备份
ssh root@192.168.1.16 '
  set -e
  T=/storage/.config/emulationstation/themes
  rm -rf "$T/.ns2-staging"
  mkdir -p "$T/.ns2-staging"
  tar xf /tmp/ns2-theme.tar -C "$T/.ns2-staging"
  [ "$(find "$T/.ns2-staging" -type f | wc -l)" -gt 200 ]
  rm -rf "$T/.ns2-bak"
  mv "$T/New-Switch2" "$T/.ns2-bak" 2>/dev/null || true
  mv "$T/.ns2-staging" "$T/New-Switch2"
  rm -rf "$T/.ns2-bak" /tmp/ns2-theme.tar
  systemctl restart essway.service
'
rm -f /tmp/ns2-theme.tar
```

确认满意后再把改动提交进 `v168-ci` 仓库的 `themes/New-Switch2/`（`rocknix/build-rootfs.sh` 打包时会直接用本目录覆盖 rootfs `/usr/share/themes/New-Switch2`）。升级刷机不清 `/storage` 时，quirk（`001-device_config`）每次开机会先清掉 `/storage` 下同名实体主题目录再软链到 `/usr/share/themes/<主题>`，新包主题一定会生效。

---
以下为上游原始说明：

# New Switch 2 — Tema para Batocera no estilo da Home do Nintendo Switch 2

![Batocera](https://img.shields.io/badge/Batocera-42%2B-E30613?style=for-the-badge&logoColor=white)
![RetroBat](https://img.shields.io/badge/RetroBat-7.2%2B-1E88E5?style=for-the-badge&logoColor=white)
![XML](https://img.shields.io/badge/XML-Tema%20ES-00599C?style=for-the-badge&logo=xml&logoColor=white)
![Python](https://img.shields.io/badge/Python-Ferramentas-3776AB?style=for-the-badge&logo=python&logoColor=white)
![Licença](https://img.shields.io/badge/Licença-CC0%201.0-lightgrey?style=for-the-badge)
![Status](https://img.shields.io/badge/Status-Em%20Testes-orange?style=for-the-badge)

<p>&nbsp;</p>

<div align="center">
  <img src="docs/img/previa-home-escuro.png" width="640" alt="Prévia da tela de sistemas do tema New Switch 2 no modo escuro">
  <h3>Um tema completo para o Batocera com a cara da Home do Switch 2: blocos quadrados, moldura pulsante, perfil no topo e várias views de jogos.</h3>
</div>

<p>&nbsp;</p>

### **Índice**

1. [📝 Descrição do Projeto](#-descrição-do-projeto)
2. [⚙️ Arquitetura e Tecnologias](#️-arquitetura-e-tecnologias)
3. [📁 Estrutura do Projeto](#-estrutura-do-projeto)
4. [🔄 Fluxo de Funcionamento](#-fluxo-de-funcionamento)
5. [🚀 Funcionalidades](#-funcionalidades)
6. [💻 Como Instalar e Usar](#-como-instalar-e-usar)
7. [🛠️ Solução de Problemas](#️-solução-de-problemas)
8. [🧭 Próximos Passos](#-próximos-passos)
9. [👥 Equipe do Projeto](#-equipe-do-projeto)
10. [✅ Conclusão](#-conclusão)
11. [📸 Prévia do Projeto](#-prévia-do-projeto)
12. [⚖️ Autoria e Direitos de Uso](#️-autoria-e-direitos-de-uso)

<p>&nbsp;</p>

## 📝 **Descrição do Projeto**

O **New Switch 2** é um tema para o **Batocera-EmulationStation** (e forks como RetroBat e Knulli) que reproduz a sensação de navegar na Home do Nintendo Switch 2: uma fileira de **blocos quadrados** com o selecionado fixo à esquerda, **moldura pulsante na cor de destaque**, nome do item acima do bloco, **perfil e status no topo** e **botões redondos** embaixo.

A versão 2.0 é uma reconstrução completa da versão 1. As ideias de funções foram inspiradas no tema PlayStation-X (várias views por sistema, menu de opções amplo, splash do jogo, sons e animações), mas **todo o XML e toda a arte foram feitos do zero**. Assim o tema continua em **CC0** e não usa marcas nem arte da Sony ou da Nintendo além dos logos de sistemas que já faziam parte deste repositório.

### **Principais Diferenciais**

* 🟦 **Visual Switch 2:** blocos quadrados, moldura que pulsa, título acima e atalhos redondos, nos modos escuro e claro.
* 🎛️ **Menu de opções completo:** 20 opções no menu do tema, incluindo 7 cores de destaque, avatar, nome do perfil, sons e vídeo.
* 🖼️ **5 views de jogos:** Home, Biblioteca, Detalhes, Destaque e Grade cheia, escolhidas por sistema com o botão **SELECT**.
* 📐 **7 proporções de tela:** 16:9, 16:10, 4:3, 3:2, 21:9, 5:3 e 5:4, com detecção automática e blocos sempre quadrados.
* 🌎 **3 idiomas:** português, inglês e espanhol, seguindo o idioma do Batocera.
* 🎵 **Sons e música:** dois pacotes de sons sintetizados e pasta de música de fundo.

<p>&nbsp;</p>

## ⚙️ **Arquitetura e Tecnologias**

```mermaid
graph LR
  subgraph Raiz
    T[theme.xml]
    S[splash.xml]
    G[gamesplash.xml]
  end
  subgraph Config
    L[lang/strings.xml]
    O[config/options.xml]
    C[config/colors.xml]
    Y[config/layout.xml]
  end
  subgraph Telas
    CO[components/common.xml]
    SY[components/system.xml]
    GI[components/gameinfo.xml]
    V[views/home · library · details]
  end
  subgraph Ferramentas
    GA[tools/gerar-assets.py]
    GL[tools/gerar-layout.py]
    VT[tools/validar-tema.py]
  end
  T --> L --> O --> C --> Y --> CO --> SY --> GI --> V
  S --> T
  G --> T
  GL --> Y
  GA --> A[(_inc/ui · icons/s2 · avatars · sounds)]
```

#### **Tecnologias Utilizadas**

| Camada | Tecnologia | Função |
| :--- | :--- | :--- |
| Tema | XML do Batocera-EmulationStation (formatVersion 7) | Views, subsets, `itemTemplate`, `storyboard` e bindings `{game:...}` |
| Fonte | Nunito (SIL OFL 1.1) | Tipografia arredondada parecida com a do console |
| Arte | PNG e SVG gerados por script | Molduras, cartões, ícones, avatares e fundo animado |
| Sons | WAV sintetizado | Clique e bolha de navegação, sem amostras de terceiros |
| Ferramentas | Python 3 + Pillow | Gerar arte, medidas por proporção e validar o tema |

<p>&nbsp;</p>

## 📁 **Estrutura do Projeto**

```bash
Batocera_Switch_Thema_2/
├── theme.xml                 # 🧩 arquivo principal (inclui tudo na ordem certa)
├── splash.xml                # 🚀 tela de carregamento do EmulationStation
├── gamesplash.xml            # 🎮 tela ao iniciar um jogo (capa, nome e atalhos)
├── custom-username.xml       # ✏️ seu nome de perfil personalizado
├── custom-avatar.png         # 🖼️ sua foto de perfil personalizada
├── _inc/
│   ├── config/               # ⚙️ opções do menu, cores e medidas por tela
│   ├── components/           # 🧱 topo, rodapé, menu, tela de sistemas e faixa de info
│   ├── views/                # 🗂️ Home, Destaque, Biblioteca, Grade cheia e Detalhes
│   ├── options/              # 🎚️ fundo animado, transições e sons (ligados pelo menu)
│   ├── systems/              # 📚 descrições dos sistemas (pt, en, es)
│   ├── lang/                 # 🌎 textos do tema
│   ├── ui/ icons/ avatars/   # 🎨 arte original
│   ├── logos/                # 🕹️ blocos dos sistemas
│   ├── sounds/ music/        # 🔊 sons de navegação e música de fundo
│   └── fonts/                # 🔤 Nunito e Oxygen
├── tools/                    # 🛠️ scripts Python (arte, layout, validação, prévia)
└── docs/img/                 # 📸 prévias
```

<p>&nbsp;</p>

## 🔄 **Fluxo de Funcionamento**

```mermaid
sequenceDiagram
  participant B as Batocera
  participant T as theme.xml
  participant O as Opções do tema
  participant V as Views
  B->>T: carrega o tema para cada sistema
  T->>O: lê subsets escolhidos (cor, avatar, sons...)
  O->>T: define variáveis (cores, medidas da tela)
  T->>V: aplica Home, Biblioteca, Detalhes...
  B->>V: SELECT troca a view só daquele sistema
```

### **Detalhamento**

1. **Textos e nome**: `strings.xml` traz os textos nos 3 idiomas e `custom-username.xml` o seu nome.
2. **Opções**: `options.xml` cria os itens do menu do tema; cada escolha vira um `ifSubset` ou `${subset.*}`.
3. **Medidas**: `layout.xml` (gerado) guarda posições e larguras para cada proporção de tela, para os blocos ficarem quadrados.
4. **Telas**: os componentes desenham topo, rodapé e menu; as views desenham as listas de jogos.
5. **Caminhos**: dentro de arquivos incluídos, todo caminho usa `${themePath}`, porque `./` aponta para a pasta do próprio arquivo.

<p>&nbsp;</p>

## 🚀 **Funcionalidades**

### **1. 🏠 Tela de sistemas (Home)**
* Fileira de blocos com o selecionado fixo à esquerda e moldura pulsante.
* Nome do sistema acima, **fabricante · ano · tipo** e quantidade de jogos abaixo.
* Descrição do sistema (27 sistemas em pt, en e es) e 6 botões redondos decorativos.
* Música de fundo vinda de `_inc/music/`.

### **2. 🎮 Listas de jogos (SELECT dentro do sistema)**
* **Home (Switch 2):** fileira de capas, nome, gênero, jogadores, selos, nota, ano, descrição e vídeo.
* **Destaque:** arte grande do jogo no fundo, logo e fileira menor embaixo.
* **Biblioteca:** grade com 2 fileiras e seleção pulsante. **Grade cheia:** 3 fileiras, só capas.
* **Detalhes:** lista à esquerda e cartão com mídia, metadados, selos e descrição à direita.

### **3. 🏷️ Selos de metadados**
* Favorito, RetroAchievements, manual, save state, Netplay, pistola de luz, volante e jogo infantil.

### **4. 🎛️ Opções do tema**
* Tipo de tela, esquema de cores, cor de destaque, foto e nome do perfil, descrição, atalhos, fundo animado, transições, sons, estilo da tela de carregamento e guia de atalhos.
* Por lista de jogos: imagem do bloco, informações, descrição, vídeo (janela, fundo ou desligado), som e atraso do vídeo, fundo com fanart e títulos na biblioteca.

### **5. 🚀 Telas de carregamento**
* **Splash** com estilo **Perfil** (avatar e nome) ou **Logo central**, com assinatura de autoria.
* **Ao iniciar um jogo:** fanart no fundo, capa com moldura, nome, sistema e guia de atalhos (HOTKEY +).

<p>&nbsp;</p>

## 💻 **Como Instalar e Usar**

### **Pré-requisitos**

* **Batocera 42 ou superior** (ou RetroBat 7.2+). Versões antigas não têm as variáveis `${subset.*}` usadas pelo tema.
* Para mexer na arte: **Python 3** com `pip install pillow` (opcional `cairosvg` para a prévia).

### **Instalação**

```bash
# 1. Baixe o tema (ou use "Code > Download ZIP" no GitHub)
git clone https://github.com/amaro-netto/Batocera_Switch_Thema_2.git

# 2. Copie a pasta para /userdata/themes/ do Batocera
#    (pela rede: \\BATOCERA\share\themes\)

# 3. No Batocera: START > Configurações da interface > Tema > Batocera_Switch_Thema_2

# 4. Ajuste em START > Configurações da interface > Opções do tema
#    Ao final, a tela de sistemas deve mostrar a fileira de blocos com a moldura colorida.
```

### **Personalizar perfil**

| O que | Como |
| :--- | :--- |
| Foto | Substitua `custom-avatar.png` (quadrada) e escolha **Foto do perfil > Personalizado** |
| Nome | Edite `custom-username.xml` e escolha **Nome do perfil > Personalizado** |
| Música | Coloque `.ogg` ou `.mp3` em `_inc/music/` |
| View por sistema | Dentro do sistema, aperte **SELECT** e escolha a view e as opções da lista |

### **Comandos do Dia a Dia**

| Comando | O que faz |
| :--- | :--- |
| `python3 tools/validar-tema.py` | Confere XML, caminhos, variáveis e opções (deve terminar com `0 erro(s)`) |
| `python3 tools/gerar-layout.py` | Recalcula `_inc/config/layout.xml` depois de mudar medidas |
| `python3 tools/gerar-assets.py` | Recria molduras, ícones, avatares e sons |
| `python3 tools/gerar-previa.py` | Recria as imagens de prévia em `docs/img/` |

<p>&nbsp;</p>

## 🛠️ **Solução de Problemas**

| Sintoma | Causa provável | O que fazer |
| :--- | :--- | :--- |
| Tema não aparece ou fica sem cores | Batocera anterior ao 42 | Atualize o Batocera |
| Blocos esticados | Proporção de tela detectada errada | Escolha o **Tipo de tela** manualmente nas opções |
| Bloco com o nome em texto | O sistema não tem arte em `_inc/logos/` | Adicione um PNG quadrado `<sistema>.png` |
| Sem descrição do sistema | Sistema sem arquivo em `_inc/systems/` | Crie `_inc/systems/<sistema>.xml` copiando outro |
| Sem som de navegação | Sons de navegação desligados | Opções do tema > **Sons de navegação** |

```bash
# Log do EmulationStation no Batocera (procure por "Theme" ou "not found")
tail -n 200 /userdata/system/logs/es_log.txt
```

<p>&nbsp;</p>

## 🧭 **Próximos Passos**

- [ ] Testar em aparelho real nas 7 proporções e ajustar medidas finas.
- [ ] Criar blocos para mais sistemas (N64, PS1, Arcade e outros).
- [ ] Adicionar capturas reais do Batocera em `docs/img/`.
- [ ] Mais idiomas.

<p>&nbsp;</p>

## 👥 **Equipe do Projeto**

<a href="https://github.com/amaro-netto" title="Amaro Netto">
  <img width="180" src="https://github.com/user-attachments/assets/b7a3a1bf-304a-4974-b75f-1d620ad6ecf1" alt="Amaro Netto Soluções"/>
</a>

<p>&nbsp;</p>

## ✅ **Conclusão**

A primeira versão do tema era bonita, mas simples: só lista e grade, poucos ajustes e vários caminhos de arquivo quebrados. A versão 2.0 nasceu para trazer as funções que temas grandes oferecem, sem perder a identidade do Switch e sem herdar licenças restritivas de outros projetos.

O resultado é um tema com cinco views de jogos, menu de opções completo, telas de carregamento próprias e ferramentas que validam tudo antes de ir para o console. Toda a arte nova é gerada por script, o que facilita ajustar cores e medidas no futuro.

> [!IMPORTANT]
> O XML foi validado por script, mas ainda precisa de teste em um Batocera real. Logos de sistemas e marcas citadas pertencem aos seus donos; o tema é um projeto de fã, sem vínculo com a Nintendo ou a Sony.

<p>&nbsp;</p>

## 📸 **Prévia do Projeto**

| Modo escuro (turquesa) | Modo claro (vermelho neon) |
| :---: | :---: |
| ![Tela de sistemas no modo escuro](docs/img/previa-home-escuro.png) | ![Tela de sistemas no modo claro](docs/img/previa-home-claro.png) |

*Prévias ilustrativas geradas por `tools/gerar-previa.py` a partir da arte e das medidas do tema.*

<p>&nbsp;</p>

## ⚖️ **Autoria e Direitos de Uso**

Este tema foi arquitetado e desenvolvido do zero por **Amaro Netto**, como projeto pessoal.

- **Desenvolvimento e Arquitetura:** Amaro Amarante da Silva Netto / [amaro-netto](https://github.com/amaro-netto) · desenvolvedor da [CTRL+3](https://ctrl3.com.br)
- **Contato:** contato@amaronetto.com.br · [amaronetto.com.br](https://amaronetto.com.br)
- **Stack Tecnológica:** XML do Batocera-EmulationStation, Python 3 (Pillow) e fonte Nunito (SIL OFL 1.1).
- **Licenciamento:** distribuído sob **CC0 1.0**. A autoria intelectual da arquitetura do tema permanece com o desenvolvedor original, conforme a legislação brasileira de direitos autorais de software (Lei 9.609/1998).
- **Créditos e inspiração:** versão 1 baseada em Iconic (Siddy212) e Switch (Lilbud). Ideias de funções inspiradas no tema [PlayStation-X](https://github.com/pajarorrojo/es-theme-PlayStation-X) de pajarorrojo (CC BY-NC-SA 4.0); nenhum código ou arte dele foi copiado.

---

<div align="center">
  <strong>© 2026 New Switch 2</strong> - Desenvolvido por <em>Amaro Netto</em> · CTRL+3.
</div>
