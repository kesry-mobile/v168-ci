#!/usr/bin/env python3
"""
 @project New Switch 2 · Tema para Batocera-EmulationStation
 @module Gerador das descrições de sistemas e coleções (_inc/systems/<pasta>.xml)
 @author amaro-netto / Amaro Amarante da Silva Netto
 @company CTRL+3 · ctrl3.com.br (desenvolvedor da empresa)
 @contact contato@amaronetto.com.br
 @date 23/12/2026
 * Ficam resguardados os direitos morais do autor original (Lei 9.609/1998).

O nome do arquivo é o nome de TEMA do sistema (campo "theme" do es_systems.yml;
quase sempre igual à pasta em /userdata/roms, ex. exceção: gamecube -> gc)
ou a pasta de tema da coleção (auto-favorites, auto-lastplayed...).
Uso: python3 tools/gerar-descricoes.py   (não sobrescreve arquivos existentes; use --todos para sobrescrever)
"""
import sys, pathlib
from xml.sax.saxutils import escape

RAIZ = pathlib.Path(__file__).resolve().parent.parent
PASTA = RAIZ / "_inc/systems"

# pasta: (en, pt, es)
SISTEMAS = {
    "3do": ("Panasonic's 32-bit CD console from 1993, built on The 3DO Company's standard. Ambitious, expensive and full of FMV experiments.",
            "Console de 32 bits em CD de 1993, fabricado pela Panasonic no padrão da The 3DO Company. Ambicioso, caro e cheio de jogos em vídeo.",
            "Consola de 32 bits en CD de 1993, fabricada por Panasonic con el estándar de The 3DO Company. Ambiciosa, cara y llena de juegos en vídeo."),
    "amiga500": ("Commodore's 1987 home computer. Its custom chips gave it arcade-like graphics and sound, and a huge European game library.",
                 "Computador da Commodore de 1987. Os chips próprios davam gráficos e som de fliperama, com uma enorme biblioteca de jogos europeus.",
                 "Ordenador de Commodore de 1987. Sus chips propios daban gráficos y sonido de arcade, con una enorme biblioteca de juegos europeos."),
    "amiga1200": ("Commodore's 1992 Amiga with the AGA chipset: 256 colors on screen and a faster CPU for more demanding games.",
                  "Amiga de 1992 com o chipset AGA: 256 cores na tela e processador mais rápido para jogos mais exigentes.",
                  "Amiga de 1992 con el chipset AGA: 256 colores en pantalla y un procesador más rápido para juegos más exigentes."),
    "amigacd32": ("Commodore's 1993 CD console based on the Amiga 1200, one of the first 32-bit consoles on the market.",
                  "Console em CD da Commodore de 1993, baseado no Amiga 1200. Um dos primeiros consoles de 32 bits do mercado.",
                  "Consola en CD de Commodore de 1993, basada en el Amiga 1200. Una de las primeras consolas de 32 bits del mercado."),
    "amstradcpc": ("Amstrad's 8-bit home computer from 1984, very popular in the UK, France and Spain, with its own monitor and tape or disk drive.",
                   "Computador de 8 bits da Amstrad de 1984, muito popular no Reino Unido, França e Espanha, com monitor próprio e fita ou disquete.",
                   "Ordenador de 8 bits de Amstrad de 1984, muy popular en Reino Unido, Francia y España, con monitor propio y cinta o disco."),
    "atari800": ("Atari's 8-bit computer line from 1979, with advanced graphics and sound chips for its time.",
                 "Linha de computadores de 8 bits da Atari de 1979, com chips de vídeo e som avançados para a época.",
                 "Línea de ordenadores de 8 bits de Atari de 1979, con chips de vídeo y sonido avanzados para su época."),
    "atari5200": ("Atari's 1982 successor to the 2600, based on its 8-bit computers, with an analog joystick and a numeric keypad.",
                  "Sucessor do Atari 2600, de 1982, baseado nos computadores de 8 bits da marca, com joystick analógico e teclado numérico.",
                  "Sucesora del Atari 2600, de 1982, basada en sus ordenadores de 8 bits, con joystick analógico y teclado numérico."),
    "atari7800": ("Atari's 1986 console, compatible with 2600 cartridges and much stronger at moving many sprites on screen.",
                  "Console da Atari de 1986, compatível com os cartuchos do 2600 e bem mais forte para mover muitos sprites na tela.",
                  "Consola de Atari de 1986, compatible con los cartuchos del 2600 y mucho más potente moviendo sprites en pantalla."),
    "atarist": ("Atari's 16-bit computer from 1985. Built-in MIDI made it a studio favorite, and it had a great game library.",
                "Computador de 16 bits da Atari de 1985. A porta MIDI embutida fez dele o queridinho dos estúdios, e tinha ótimos jogos.",
                "Ordenador de 16 bits de Atari de 1985. Su MIDI integrado lo hizo favorito en los estudios, y tenía grandes juegos."),
    "atarijaguar": ("Atari's last console, released in 1993 and marketed as the first 64-bit system.",
               "Último console da Atari, lançado em 1993 e vendido como o primeiro sistema de 64 bits.",
               "Última consola de Atari, lanzada en 1993 y vendida como el primer sistema de 64 bits."),
    "atarilynx": ("Atari's 1989 handheld with a backlit color screen, hardware sprite scaling and the option to play upside down for lefties.",
             "Portátil da Atari de 1989 com tela colorida iluminada, zoom de sprites por hardware e opção de jogar de cabeça para baixo para canhotos.",
             "Portátil de Atari de 1989 con pantalla a color iluminada, escalado de sprites por hardware y modo invertido para zurdos."),
    "atomiswave": ("Sammy's 1999 arcade board based on Dreamcast hardware, home of many fighting games.",
                   "Placa de fliperama da Sammy de 1999, baseada no hardware do Dreamcast, casa de muitos jogos de luta.",
                   "Placa arcade de Sammy de 1999, basada en el hardware de Dreamcast, hogar de muchos juegos de lucha."),
    "c64": ("Commodore 64, from 1982, the best-selling single home computer model of all time, with the legendary SID sound chip.",
            "Commodore 64, de 1982, o modelo de computador doméstico mais vendido da história, com o lendário chip de som SID.",
            "Commodore 64, de 1982, el modelo de ordenador doméstico más vendido de la historia, con el legendario chip de sonido SID."),
    "channelf": ("Fairchild Channel F, from 1976, the first console with interchangeable programmable cartridges.",
                 "Fairchild Channel F, de 1976, o primeiro console com cartuchos programáveis intercambiáveis.",
                 "Fairchild Channel F, de 1976, la primera consola con cartuchos programables intercambiables."),
    "colecovision": ("Coleco's 1982 console, famous for near-arcade ports like Donkey Kong.",
                     "Console da Coleco de 1982, famoso pelas conversões quase iguais ao fliperama, como Donkey Kong.",
                     "Consola de Coleco de 1982, famosa por conversiones casi idénticas al arcade, como Donkey Kong."),
    "cps1": ("Capcom Play System, Capcom's 1988 arcade board, home of Street Fighter II, Final Fight and Ghouls'n Ghosts.",
             "Capcom Play System, a placa de fliperama da Capcom de 1988, casa de Street Fighter II, Final Fight e Ghouls'n Ghosts.",
             "Capcom Play System, la placa arcade de Capcom de 1988, hogar de Street Fighter II, Final Fight y Ghouls'n Ghosts."),
    "cps2": ("Capcom's 1993 arcade board with encrypted games: Super Street Fighter II, Darkstalkers, Marvel vs. Capcom and many beat 'em ups.",
             "Placa de fliperama da Capcom de 1993 com jogos criptografados: Super Street Fighter II, Darkstalkers, Marvel vs. Capcom e muitos de briga de rua.",
             "Placa arcade de Capcom de 1993 con juegos cifrados: Super Street Fighter II, Darkstalkers, Marvel vs. Capcom y muchos beat 'em ups."),
    "cps3": ("Capcom's 1996 CD arcade board, with hand-drawn animation like Street Fighter III and JoJo's Bizarre Adventure.",
             "Placa de fliperama em CD da Capcom de 1996, com animação desenhada à mão como Street Fighter III e JoJo's Bizarre Adventure.",
             "Placa arcade en CD de Capcom de 1996, con animación dibujada a mano como Street Fighter III y JoJo's Bizarre Adventure."),
    "pc": ("MS-DOS PC games from the 80s and 90s: adventures, shooters, strategy and the classics that defined PC gaming.",
            "Jogos de PC do MS-DOS dos anos 80 e 90: aventuras, tiro, estratégia e os clássicos que definiram os jogos de computador.",
            "Juegos de PC de MS-DOS de los 80 y 90: aventuras, disparos, estrategia y los clásicos que definieron el juego en PC."),
    "fds": ("Famicom Disk System, the 1986 disk drive for the Japanese Famicom, where Zelda and Metroid first appeared.",
            "Famicom Disk System, o leitor de disquetes de 1986 do Famicom japonês, onde Zelda e Metroid estrearam.",
            "Famicom Disk System, la disquetera de 1986 de la Famicom japonesa, donde debutaron Zelda y Metroid."),
    "gameandwatch": ("Nintendo's LCD handhelds from 1980. One game per device, with a clock and alarm, and the origin of the D-pad.",
                     "Portáteis de LCD da Nintendo de 1980. Um jogo por aparelho, com relógio e alarme, e a origem do direcional em cruz.",
                     "Portátiles LCD de Nintendo de 1980. Un juego por aparato, con reloj y alarma, y el origen de la cruceta."),
    "intellivision": ("Mattel's 1979 console, the Atari 2600's big rival, with a 16-button keypad controller and overlay cards.",
                      "Console da Mattel de 1979, grande rival do Atari 2600, com controle de teclado numérico e cartelas por jogo.",
                      "Consola de Mattel de 1979, gran rival del Atari 2600, con mando de teclado numérico y plantillas por juego."),
    "daphne": ("Laserdisc arcade games like Dragon's Lair and Space Ace, with full cartoon animation from the 80s.",
                  "Fliperamas em laserdisc como Dragon's Lair e Space Ace, com animação de desenho animado dos anos 80.",
                  "Arcades en laserdisc como Dragon's Lair y Space Ace, con animación de dibujos de los años 80."),
    "model2": ("Sega's 1993 3D arcade board: Daytona USA, Virtua Fighter 2, Sega Rally and The House of the Dead.",
               "Placa 3D de fliperama da Sega de 1993: Daytona USA, Virtua Fighter 2, Sega Rally e The House of the Dead.",
               "Placa arcade 3D de Sega de 1993: Daytona USA, Virtua Fighter 2, Sega Rally y The House of the Dead."),
    "model3": ("Sega's 1996 arcade board, the most powerful of its time: Virtua Fighter 3, Scud Race and Daytona USA 2.",
               "Placa de fliperama da Sega de 1996, a mais poderosa da época: Virtua Fighter 3, Scud Race e Daytona USA 2.",
               "Placa arcade de Sega de 1996, la más potente de su época: Virtua Fighter 3, Scud Race y Daytona USA 2."),
    "msx1": ("MSX, the 1983 home computer standard led by Microsoft and ASCII. Huge in Japan and Brazil, with Konami classics like Metal Gear.",
             "MSX, o padrão de computador de 1983 criado pela Microsoft e ASCII. Fez sucesso no Japão e no Brasil (Expert e Hotbit), com clássicos da Konami como Metal Gear.",
             "MSX, el estándar de ordenador de 1983 creado por Microsoft y ASCII. Exitoso en Japón, España y Brasil, con clásicos de Konami como Metal Gear."),
    "msx2": ("MSX2, the 1985 evolution of the standard, with better graphics, more colors and games like Metal Gear 2 and Space Manbow.",
             "MSX2, a evolução de 1985 do padrão, com gráficos melhores, mais cores e jogos como Metal Gear 2 e Space Manbow.",
             "MSX2, la evolución de 1985 del estándar, con mejores gráficos, más colores y juegos como Metal Gear 2 y Space Manbow."),
    "naomi": ("Sega's 1998 arcade board based on Dreamcast hardware: Crazy Taxi, Marvel vs. Capcom 2 and many more.",
              "Placa de fliperama da Sega de 1998, baseada no Dreamcast: Crazy Taxi, Marvel vs. Capcom 2 e muitos outros.",
              "Placa arcade de Sega de 1998, basada en Dreamcast: Crazy Taxi, Marvel vs. Capcom 2 y muchos más."),
    "neogeocd": ("SNK's 1994 CD version of the Neo Geo, bringing the arcade library home at a lower price, with long loading times.",
                 "Versão em CD do Neo Geo, de 1994, que levou os jogos do fliperama para casa por um preço menor, com carregamentos longos.",
                 "Versión en CD de la Neo Geo, de 1994, que llevó los juegos arcade a casa a menor precio, con cargas largas."),
    "ngp": ("Neo Geo Pocket, SNK's 1998 monochrome handheld, with a clicky micro-switch joystick.",
            "Neo Geo Pocket, o portátil monocromático da SNK de 1998, com um joystick de micro-switch bem preciso.",
            "Neo Geo Pocket, la portátil monocroma de SNK de 1998, con un joystick de micro-switch muy preciso."),
    "ngpc": ("Neo Geo Pocket Color, SNK's 1999 handheld. Great fighting games and card games, and a joystick praised to this day.",
             "Neo Geo Pocket Color, o portátil da SNK de 1999. Ótimos jogos de luta e de cartas, e um joystick elogiado até hoje.",
             "Neo Geo Pocket Color, la portátil de SNK de 1999. Grandes juegos de lucha y de cartas, y un joystick elogiado hasta hoy."),
    "odyssey2": ("Magnavox Odyssey 2, from 1978, sold in Brazil by Philips. It had a full keyboard built into the console.",
             "Magnavox Odyssey 2, de 1978, vendido no Brasil pela Philips como Odyssey. Tinha um teclado completo no próprio console.",
             "Magnavox Odyssey 2, de 1978, vendida en Europa como Philips Videopac. Tenía un teclado completo en la consola."),
    "pce-cd": ("The 1988 CD-ROM add-on for the PC Engine, the first CD system for a console, with CD audio and animated scenes.",
                   "O CD-ROM de 1988 do PC Engine, o primeiro leitor de CD para console, com música em CD e cenas animadas.",
                   "El CD-ROM de 1988 de PC Engine, el primer lector de CD para consola, con música en CD y escenas animadas."),
    "pcfx": ("NEC's 1994 32-bit console, the PC Engine's successor, focused on anime-style games and full-motion video.",
             "Console de 32 bits da NEC de 1994, sucessor do PC Engine, focado em jogos no estilo anime e vídeo em tela cheia.",
             "Consola de 32 bits de NEC de 1994, sucesora de PC Engine, centrada en juegos de estilo anime y vídeo a pantalla completa."),
    "pokemini": ("Nintendo's tiny 2001 handheld for Pokémon minigames, with a rumble motor, an infrared port and a shake sensor.",
                 "Mini portátil da Nintendo de 2001 para minijogos de Pokémon, com vibração, infravermelho e sensor de chacoalhar.",
                 "Mini portátil de Nintendo de 2001 para minijuegos de Pokémon, con vibración, infrarrojos y sensor de sacudidas."),
    "ports": ("Native ports of classic games and engines, like Doom, Quake and Cave Story, running directly on Batocera.",
              "Versões nativas de jogos e motores clássicos, como Doom, Quake e Cave Story, rodando direto no Batocera.",
              "Versiones nativas de juegos y motores clásicos, como Doom, Quake y Cave Story, ejecutándose directamente en Batocera."),
    "ps3": ("Sony's 2006 console with the Cell processor, Blu-ray and the beginning of trophies and the PlayStation Network.",
            "Console da Sony de 2006 com processador Cell, Blu-ray e o início dos troféus e da PlayStation Network.",
            "Consola de Sony de 2006 con procesador Cell, Blu-ray y el inicio de los trofeos y de PlayStation Network."),
    "psvita": ("Sony's 2011 handheld with an OLED screen, two analog sticks and a rear touch panel.",
               "Portátil da Sony de 2011 com tela OLED, dois analógicos e painel de toque traseiro.",
               "Portátil de Sony de 2011 con pantalla OLED, dos sticks analógicos y panel táctil trasero."),
    "scummvm": ("Classic point-and-click adventures from LucasArts, Sierra and others, like Monkey Island and Day of the Tentacle.",
                "Aventuras clássicas de apontar e clicar da LucasArts, Sierra e outras, como Monkey Island e Day of the Tentacle.",
                "Aventuras gráficas clásicas de LucasArts, Sierra y otras, como Monkey Island y Day of the Tentacle."),
    "sega32x": ("Sega's 1994 add-on that plugged into the Mega Drive cartridge slot to add 32-bit power.",
                "Acessório da Sega de 1994 que encaixava no slot de cartucho do Mega Drive para dar poder de 32 bits.",
                "Accesorio de Sega de 1994 que se conectaba a la ranura de cartucho de la Mega Drive para darle potencia de 32 bits."),
    "sg-1000": ("Sega's first home console, released in Japan in 1983, the same day as Nintendo's Famicom.",
               "Primeiro console caseiro da Sega, lançado no Japão em 1983, no mesmo dia do Famicom da Nintendo.",
               "Primera consola doméstica de Sega, lanzada en Japón en 1983, el mismo día que la Famicom de Nintendo."),
    "supergrafx": ("NEC's 1989 upgraded PC Engine with double the graphics hardware. Only a handful of games were made for it.",
                   "Versão turbinada do PC Engine de 1989, com o dobro de hardware gráfico. Recebeu poucos jogos exclusivos.",
                   "Versión mejorada de PC Engine de 1989, con el doble de hardware gráfico. Recibió pocos juegos exclusivos."),
    "switch": ("Nintendo's 2017 hybrid console that works on the TV and as a handheld, with detachable Joy-Con controllers.",
               "Console híbrido da Nintendo de 2017, que funciona na TV e como portátil, com controles Joy-Con destacáveis.",
               "Consola híbrida de Nintendo de 2017, que funciona en la TV y como portátil, con mandos Joy-Con desmontables."),
    "vectrex": ("GCE's 1982 console with its own vector screen, sharp lines and color overlays placed over the display.",
                "Console da GCE de 1982 com tela vetorial própria, linhas nítidas e películas coloridas sobre a tela.",
                "Consola de GCE de 1982 con su propia pantalla vectorial, líneas nítidas y láminas de color sobre la pantalla."),
    "virtualboy": ("Nintendo's 1995 stereoscopic 3D console with red graphics, played on a table with your face in the visor.",
                   "Console 3D estereoscópico da Nintendo de 1995, com gráficos vermelhos, jogado na mesa com o rosto no visor.",
                   "Consola 3D estereoscópica de Nintendo de 1995, con gráficos rojos, jugada en la mesa con la cara en el visor."),
    "wiiu": ("Nintendo's 2012 console with the GamePad, a controller with its own touch screen for playing without the TV.",
             "Console da Nintendo de 2012 com o GamePad, um controle com tela de toque própria para jogar sem a TV.",
             "Consola de Nintendo de 2012 con el GamePad, un mando con pantalla táctil propia para jugar sin la TV."),
    "wonderswan": ("Bandai's 1999 WonderSwan, designed by Gunpei Yokoi. It can be played vertically or horizontally.",
              "WonderSwan, o portátil da Bandai de 1999, criado por Gunpei Yokoi. Dá para jogar na vertical ou na horizontal.",
              "WonderSwan, la portátil de Bandai de 1999, creada por Gunpei Yokoi. Se puede jugar en vertical u horizontal."),
    "wonderswancolor": ("WonderSwan Color, from 2000, the color version of Bandai's handheld, with many Final Fantasy remakes in Japan.",
               "WonderSwan Color, de 2000, a versão colorida do portátil da Bandai, com vários remakes de Final Fantasy no Japão.",
               "WonderSwan Color, de 2000, la versión a color de la portátil de Bandai, con varios remakes de Final Fantasy en Japón."),
    "x68000": ("Sharp's 1987 Japanese computer, famous for near-perfect arcade ports like Street Fighter II and Gradius.",
               "Computador japonês da Sharp de 1987, famoso por conversões quase perfeitas de fliperama como Street Fighter II e Gradius.",
               "Ordenador japonés de Sharp de 1987, famoso por conversiones casi perfectas de arcade como Street Fighter II y Gradius."),
    "xbox": ("Microsoft's first console, from 2001, with a built-in hard drive, Halo and the start of Xbox Live.",
             "Primeiro console da Microsoft, de 2001, com disco rígido embutido, Halo e o início da Xbox Live.",
             "Primera consola de Microsoft, de 2001, con disco duro integrado, Halo y el inicio de Xbox Live."),
    "xbox360": ("Microsoft's 2005 console that popularized achievements and online play on consoles.",
                "Console da Microsoft de 2005 que popularizou as conquistas e o jogo online nos consoles.",
                "Consola de Microsoft de 2005 que popularizó los logros y el juego online en consolas."),
    "zxspectrum": ("Sinclair's 1982 British computer with rubber keys, the start of the UK games industry.",
                   "Computador britânico da Sinclair de 1982, com teclas de borracha, que deu início à indústria de jogos do Reino Unido.",
                   "Ordenador británico de Sinclair de 1982, con teclas de goma, que dio inicio a la industria de videojuegos británica."),
}

# coleções: (descrição en, pt, es)
COLECOES = {
    "auto-allgames": ("Every game from every system in one place.", "Todos os jogos de todos os sistemas em um só lugar.", "Todos los juegos de todos los sistemas en un solo lugar."),
    "auto-favorites": ("The games you marked as favorites.", "Os jogos que você marcou como favoritos.", "Los juegos que marcaste como favoritos."),
    "auto-lastplayed": ("The games you played most recently, newest first.", "Os jogos que você jogou por último, do mais recente para o mais antigo.", "Los juegos que jugaste últimamente, del más reciente al más antiguo."),
    "auto-neverplayed": ("Games you have not opened yet. A good place to find something new.", "Jogos que você ainda não abriu. Um bom lugar para descobrir algo novo.", "Juegos que todavía no abriste. Un buen lugar para descubrir algo nuevo."),
    "auto-at2players": ("Games for two or more players, to play together on the couch.", "Jogos para dois ou mais jogadores, para jogar junto no sofá.", "Juegos para dos o más jugadores, para jugar juntos en el sofá."),
    "auto-at4players": ("Games for four or more players, for parties.", "Jogos para quatro ou mais jogadores, para festa.", "Juegos para cuatro o más jugadores, para fiestas."),
    "auto-retroachievements": ("Games with RetroAchievements: unlock achievements while you play.", "Jogos com RetroAchievements: desbloqueie conquistas enquanto joga.", "Juegos con RetroAchievements: desbloquea logros mientras juegas."),
    "arcade": ("Every arcade system together: MAME, FinalBurn Neo, Neo Geo, CPS and more.", "Todos os fliperamas juntos: MAME, FinalBurn Neo, Neo Geo, CPS e outros.", "Todos los arcades juntos: MAME, FinalBurn Neo, Neo Geo, CPS y más."),
    "auto-verticalarcade": ("Arcade games with a vertical screen, like classic shooters.", "Fliperamas de tela vertical, como os clássicos de navinha.", "Arcades de pantalla vertical, como los clásicos de naves."),
    "auto-lightgun": ("Light gun games, to play with a gun or the mouse.", "Jogos de pistola, para jogar com pistola ou mouse.", "Juegos de pistola, para jugar con pistola o ratón."),
    "auto-wheel": ("Racing games that support a steering wheel.", "Jogos de corrida que aceitam volante.", "Juegos de carreras que admiten volante."),
    "auto-trackball": ("Games made for a trackball.", "Jogos feitos para trackball.", "Juegos hechos para trackball."),
    "auto-spinner": ("Games made for a spinner, like Arkanoid.", "Jogos feitos para spinner, como Arkanoid.", "Juegos hechos para spinner, como Arkanoid."),
    "custom-collections": ("Collections you created yourself.", "As coleções que você mesmo criou.", "Las colecciones que creaste tú mismo."),
}
COL_INFO = ("Collection", "Coleção", "Colección")

CAB = """<?xml version="1.0" encoding="UTF-8"?>
<!--
 @project New Switch 2 · Tema para Batocera-EmulationStation
 @module Descrição {tipo} "{nome}" (texto original do autor)
 @author amaro-netto / Amaro Amarante da Silva Netto
 @company CTRL+3 · ctrl3.com.br (desenvolvedor da empresa)
 @contact contato@amaronetto.com.br
 @date 23/12/2026
 * Ficam resguardados os direitos morais do autor original (Lei 9.609/1998).
-->
<theme>
    <formatVersion>7</formatVersion>
    <view name="system">
"""


def bloco(nome, txt):
    en, pt, es = (escape(t) for t in txt)
    return (f'        <text name="{nome}" extra="true">\n'
            f'            <text>{en}</text>\n'
            f'            <text lang="pt">{pt}</text>\n'
            f'            <text lang="es">{es}</text>\n'
            f'        </text>\n')


def gravar(nome, conteudo, todos):
    arq = PASTA / f"{nome}.xml"
    if arq.exists() and not todos:
        return False
    arq.write_text(conteudo, encoding="utf-8")
    return True


if __name__ == "__main__":
    todos = "--todos" in sys.argv
    n = 0
    for nome, txt in SISTEMAS.items():
        xml = CAB.format(tipo="do sistema", nome=nome) + bloco("s2-sysdesc", txt).replace('extra="true">', 'extra="true" ifSubset="system-description:yes">', 1) + "    </view>\n</theme>\n"
        n += gravar(nome, xml, todos)
    for nome, txt in COLECOES.items():
        # Coleções: troca "fabricante · ano · tipo" (que sai "Desconhecido") por "Coleção"
        xml = (CAB.format(tipo="da coleção", nome=nome)
               + bloco("s2-sysdesc", txt).replace('extra="true">', 'extra="true" ifSubset="system-description:yes">', 1)
               + bloco("s2-sysinfo", COL_INFO)
               + "    </view>\n</theme>\n")
        n += gravar(nome, xml, True)
    print(f"{n} arquivo(s) gravado(s) em {PASTA}")
