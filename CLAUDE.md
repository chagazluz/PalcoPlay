# PalcoPlay — contexto de desenvolvimento

Player de YouTube para eventos (igreja, rádio, escola), para Windows 10/11 64 bits.
Toca sem anúncios, com fila, áudio no som ou vídeo em tela cheia no telão, e continua
tocando se a internet cair (cache do vídeo inteiro). Responda ao usuário em português (Brasil),
linguagem simples: ele é operador de mídia, não programador.

## Estrutura

| Caminho | O que é |
|---|---|
| `app/PalcoPlay.ps1` | O app inteiro (PowerShell 5 + WinForms, ~1000 linhas). **UTF-8 com BOM** (obrigatório para o PS 5 ler os acentos). |
| `app/Abrir PalcoPlay.vbs` | Lança o .ps1 sem janela de console (alvo dos atalhos). |
| `app/PalcoPlay.ico`, `app/logo.png` | Logo: play com ondas de som sobre palco, laranja e magenta. |
| `app/LEIA - Como usar.txt` | Guia do usuário (atualizar quando mudar funcionalidade). |
| `app/LICENCAS.txt` | Licenças de terceiros (mpv é GPL: manter link do código-fonte). |
| `bin/` | Binários de terceiros, **fora do git** (~190 MB): mpv.exe 0.42, vulkan-1.dll, yt-dlp.exe 2026.12.12, deno.exe 2.9.9, msvcp140/vcruntime140/vcruntime140_1.dll. Recuperados de dentro do instalador original. |
| `instalador/Instalador.cs` | Instalador WinForms em C# com `payload.zip` embutido como recurso. |
| `instalador/app.manifest` | asInvoker (sem pedir admin) + dpiAware. |
| `instalador/LEIA-ME.txt` | Vai junto no zip de distribuição. |
| `build.sh` | Gera `dist/Instalar-PalcoPlay.exe` e `dist/PalcoPlay-Instalador.zip`. |

## Compilar

Linux (este ambiente): `./build.sh` (~15 s). Precisa de `mono-devel`, `binutils-mingw-w64-x86-64`, `cpp`, `zip`:
```bash
sudo apt-get install -y mono-devel binutils-mingw-w64-x86-64 zip
```
- O `mcs` não aceita `/win32manifest`, por isso o build gera um `.res` com `windres --preprocessor=cpp -O res`
  contendo ícone + manifesto + VERSIONINFO e passa via `-win32res`. Versão: `VERSAO` no build.sh e
  `AssemblyVersion` no Instalador.cs (manter iguais; `DisplayVersion` no registro também está fixo em "1.0").
- O .ps1 não é compilado: só vai dentro do payload. Validar sintaxe com `pwsh` (tarball do GitHub do PowerShell):
  `pwsh -NoProfile -Command '$e=$null;$t=$null;[void][System.Management.Automation.Language.Parser]::ParseFile("app/PalcoPlay.ps1",[ref]$t,[ref]$e);$e'`

Windows (como foi feito originalmente): montar `pacote\` (app + `bin\`), compactar como `payload.zip` e:
```powershell
$fw='C:\Windows\Microsoft.NET\Framework64\v4.0.30319'
& "$fw\csc.exe" /nologo /target:winexe /optimize+ /out:Instalar-PalcoPlay.exe /win32icon:pacote\PalcoPlay.ico /win32manifest:app.manifest /resource:payload.zip,payload.zip /resource:pacote\logo.png,logo.png /r:System.dll /r:System.Core.dll /r:Microsoft.CSharp.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:"$fw\System.IO.Compression.dll" Instalador.cs
```
Teste sem mexer no PC: `Instalar-PalcoPlay.exe /S /D=C:\Teste\PalcoPlay /SOMENTEARQUIVOS`.

## Instalador (comportamento)
- Instala em `C:\PalcoPlay` (pasta mudável), sem admin e sem internet. Extrai cada arquivo como `.novo` e troca.
- Cria atalho no Menu Iniciar (sempre) e na Área de Trabalho (opcional) apontando para `wscript.exe "Abrir PalcoPlay.vbs"`.
- Registra desinstalador em `HKCU\...\Uninstall\PalcoPlay` e grava `Desinstalar PalcoPlay.ps1`
  (mata mpv/Edge do PalcoPlay, remove atalhos, registro, cache e a pasta inteira).
- Não instala se o app estiver aberto (mutex `Global\PalcoPlayApp`).
- Reinstalar por cima mantém `config.json`, `historico\`, `logs\`, `perfil-youtube\`.
- Escala manual pela DPI (`Scale(f)` com `AutoScaleMode.None`): só funciona certo com o manifesto dpiAware.
- Textos dizem "eventos" (o usuário pediu para tirar "culto" de tudo).

## Arquitetura do app (PalcoPlay.ps1)
- **Ferramentas**: `Find-Tool` procura em `bin\` → pacotes do WinGet → PATH. Deno é passado ao yt-dlp
  (`--js-runtimes deno:<caminho>`); sem ele o YouTube recusa vídeos com 403.
- **Player**: um processo `mpv.exe` por vídeo, controlado por named pipe IPC (`\\.\pipe\PalcoPlay_<PID>_<n>`,
  funções `Open-Pipe`/`Invoke-Mpv`/`Get-Prop`/`Set-Prop`). Cache em disco em `%TEMP%\PalcoPlayCache\p<n>`
  (`--demuxer-max-bytes=1500MiB`, readahead 36000 s), apagado ao fechar/abrir.
- **Fila**: `$script:Queue`; `Cur` (atual) e `Nxt` (próxima) ficam carregados ao mesmo tempo (máx. 2 mpv,
  ~250 MB cada em 1080p). `Pre` = pré-carga do resultado selecionado na busca após 2,5 s parado
  (`$preTimer`; não diminuir, evita bloqueio do YouTube). Tocar/Projetar com pré-carga sai em ~0,4 s.
- **Janelas do mpv**: nascem fora da tela (`--geometry=...+-4000+-4000`), com dona invisível (`DonaWin`),
  sem botão na barra e ignorando Alt+F4. `Guard-Janelas` re-esconde se o mpv reaparecer.
  Ao projetar: tela cheia por **número** da tela (`--fs-screen`/`--screen` via `Get-TelaoIndex`; por nome não funciona),
  protegida do Aero Peek (DWM) e volta sozinha após Win+D.
- **Dois telões** (pedido de 20/12, PC com 3 monitores): a lista "Telão" ganha opções "Telas X e Y (as duas juntas)"
  para cada par de telas não principais (`Cfg.Telao` + `Cfg.Espelho`). O vídeo continua num mpv só, na tela `Telao`; a
  classe C# `Espelho` (Form preto, sem barra, topmost, não ativa, criado em contexto DPI PerMonitorV2 para usar pixels
  reais) mostra uma miniatura DWM ao vivo da janela do mpv (`DwmRegisterThumbnail`) em tela cheia na tela `Espelho`,
  mantendo a proporção. `Update-Espelho` roda no relógio (500 ms) e em `Set-Mode`; registra `ESPELHO`/`ESPELHO ERRO` no log.
  Testado e aprovado pelo usuário em 27/12 no PC de 3 monitores. Alternativa sem código: Configurações > Tela > "Duplicar estas telas" para 2 e 3.
- **Qualidade**: `Get-Formato` = H.264 (avc1) até 1080/720/480p (escolha no topo, salva em config).
- **Busca**: yt-dlp `ytsearch15` ou link de vídeo/playlist. `Get-VideoId` só trata como vídeo direto se for
  link (bug antigo: "fernandinho" tem 11 letras e virava ID).
- **Falhas**: `Test-Falhou`/`Handle-Falha` detecta vídeo que "terminou" sem tocar, tenta 1 vez e avisa.
  Se o log tiver "Sign in to confirm you're not a bot" → `Confirm-Robo`: abre o Edge com perfil próprio
  (`perfil-youtube\`), usuário loga numa conta Google, e o yt-dlp extrai `perfil-youtube\cookies.txt`
  (`--cookies-from-browser edge:...`), usado depois em busca e player. Não fica retentando quando bloqueado.
  Essa pasta contém o login: nunca copiar para backup/pacote.
- **Histórico**: `historico\AAAA-MM-DD.txt`, uma linha por música, só *append*
  (`HH:mm | duração | título | url`; o título pode conter `|`, a URL é o último campo). Apaga > 30 dias.
  Não usar ConvertTo-Json para listas (bug do PS 5 que aninhava a lista e perdia itens).
- **Logs**: `logs\AAAA-MM-DD.log` (tudo do dia), `logs\falha-*.log` (log do mpv de cada vídeo que falhou) e
  `logs\travou-*.log` (log do mpv de música que engasgou). Apaga > 15 dias. `Test-Travadas` roda ao parar cada player
  que tocou e grava `TRAVOU #n: ... engasgos do audio (PC ocupado) ... pausas esperando a internet ...` com os horários
  (linhas `underrun` e `Enter buffering` do log do mpv depois de `TPlay`).
- **Prioridade/engasgos** (19/12, rádio, PC fraco 1152x720): o áudio engasgou 2 vezes no horário em que a próxima
  música carregava (yt-dlp + Deno levam ~13 s de CPU por vídeo). Agora: todo mpv nasce `BelowNormal` (yt-dlp/Deno filhos
  herdam), a música tocando sobe para `AboveNormal` em `Set-Mode`, buscas (`Invoke-Hidden`) rodam `BelowNormal`, e
  `--audio-buffer=1` (folga de 1 s; volume/fade respondem até ~1 s depois). Se ainda travar, próximo passo: desligar a
  decodificação de vídeo no modo áudio (`vid=no`, religar ao projetar — testar se dá engasgo na troca).
- **Janela**: tamanho fixo; ao abrir mede a área útil do monitor do mouse e encolhe tudo proporcionalmente
  (`Set-FonteEscala`) se não couber; testado em 1024x560 e 800x450. Tema escuro. AppUserModelID `PalcoPlay.App`
  para o ícone certo na barra de tarefas. Mutex impede abrir duas vezes; ao abrir mata mpv órfãos.
- **Atualização do yt-dlp**: automática 20 s depois de abrir (`$autoTimer` → `Start-AutoAtualizar`), em segundo plano
  e prioridade baixa, só para `bin\yt-dlp.exe`: roda `-U --update-to stable` se a última verificação bem-sucedida
  (`Cfg.YtDlpChecado`) tiver mais de 3 dias e a última tentativa (`Cfg.YtDlpTentado`) mais de 20 h (sem internet tenta
  no dia seguinte). `Test-AutoAtualizar` (relógio) registra `AUTO-ATUALIZAR:` no log; mata após 5 min. O botão
  "Atualizar YouTube" faz o mesmo na hora (espera a automática terminar, se estiver rodando) e conta como verificação.
- **Config**: `config.json` (Telao, Volume, Auto, Qualidade).

## Pendências / problemas conhecidos
1. Instalador e desinstalador ainda não testados num computador novo (só por cima de instalação existente).
2. Aero Peek no telão não pôde ser testado por comando (confirmar com o usuário).

## Fora de escopo (decidido com o usuário)
- Não forjar visualizações. O botão "Prévia no YouTube" abre o vídeo no site oficial para contar a view de verdade.
- Não baixar vídeos como arquivo: só cache temporário durante a execução.
