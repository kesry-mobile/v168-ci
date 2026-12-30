# V168 自定义 Switch 主题（基于 New Switch 2）

本仓库专门用于修改我们 V168（ROCKNIX）上的 Switch 风格主界面主题，基于
[amaro-netto/Batocera_Switch_Thema_2](https://github.com/amaro-netto/Batocera_Switch_Thema_2)（CC0 协议）修改，原版权声明保留。

## V168 分工说明（重要）

本主题只随 V168 的定制 EmulationStation（`rocknix/prebuilt/emulationstation`，补丁在 `es-custom` 分支）生效原生 Switch 界面：

- 首页大封面软件横排、游戏 5×2 方形封面网格列表、右下圆形快捷栏、电源菜单由定制 ES 的 C++ 直接绘制，
  触发标记是 `_inc/components/system.xml` 里的 `<image name="swbar1" ...>`。因此 `system.xml` 里**不要**再加额外的静态 extra（`extra="static"`），
  否则会和 C++ 自绘画面叠在一起。C++ 自绘只白名单渲染 `common.xml` 里的 5 个顶栏/背景静态元素：
  `s2-bg`、`s2-avatar-ring`、`s2-avatar`、`s2-username`、`s2-status`。
- 菜单与字体：`_inc/components/common.xml` 的 `menu` / `helpsystem` 以及顶栏文字统一用
  `/usr/share/fonts/truetype/noto-cjk/NotoSansCJKsc-Regular.otf`（中英同字体，避免 Nunito 与中文回退字形基线不一）；主色为 Switch 蓝青 `#00C3E3`。

## 目录里是什么

- `theme.xml`：主题入口，声明了 `defaultView` 和各个 `<include>`。
- `_inc/components/system.xml`：Switch 首页开关标记 `swbar1` 与 ES 内部基础机种元素（首页本体由 C++ 自绘）。
- `_inc/views/`：`gamecarousel` / `grid` / `basic` / `detailed` 等视图 XML（New-Switch2 下游戏列表由 C++ 自绘网格，切到其它主题才用原视图）。
- `_inc/components/common.xml`：背景渐变、左上角头像与用户名、右上角时钟/Wi-Fi/电量（`s2-status`）、底部帮助提示（`help`）和 Switch 全屏菜单配色字体。
- `_inc/config/options.xml`、`colors.xml`、`layout.xml`：主题选项、颜色、尺寸（顶栏头像变量仍来自 `layout.xml`）。
- `_inc/bar/`、`_inc/ui/`：C++ 首页/网格直接读取的圆图标、圆底、`tile-card.png` 圆角卡片底、`tile-frame.png` 选中描边、`pill.png` 胶囊按钮与音效素材。
- `_inc/lang/strings.xml`：主题里显示的文字（默认 `<variables>` 块就是中文界面看到的文字）。

## 不用刷机，直接同步到手机看效果

手机连上家里 2.4G Wi-Fi 后（例如 IP 为 `192.168.1.16`），在本仓库目录执行：

```bash
# 把 /storage 下的主题软链接替换成可写目录（只删软链接本身，不碰系统目录）
ssh root@192.168.1.16 'rm -f /storage/.config/emulationstation/themes/New-Switch2 && mkdir -p /storage/.config/emulationstation/themes/New-Switch2'
# 上传主题运行文件
tar cf - --exclude='.git' --exclude='tools' --exclude='docs' . | ssh root@192.168.1.16 'tar xf - -C /storage/.config/emulationstation/themes/New-Switch2'
# 重启主界面（屏幕会闪一下，几秒后回来）
ssh root@192.168.1.16 'systemctl restart essway.service'
```

确认满意后再把改动同步进 `v168-ci` 的主题打包里，做成开机内置版本。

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
