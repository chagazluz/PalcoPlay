# PalcoPlay

Player de YouTube para eventos (igrejas, rádios, escolas) no Windows 10/11:
sem anúncios, com fila de músicas, áudio no som ou vídeo em tela cheia no telão
(em uma ou duas telas ao mesmo tempo), e que continua tocando se a internet cair.

- Pesquisa e prévia dentro do app; "Prévia no YouTube" abre o site oficial e conta a visualização.
- Fila com a música atual e a próxima já carregadas.
- Histórico do dia, escolha de qualidade (1080p/720p/480p) e logs para achar problemas.
- Confirmação "não sou robô" pelo próprio app quando o YouTube pedir.
- Atualiza o yt-dlp sozinho a cada 3 dias.

## Estrutura

- `app/` — o programa (`PalcoPlay.ps1`, PowerShell + WinForms) e o guia `LEIA - Como usar.txt`.
- `instalador/` — instalador em C# (`Instalador.cs`) que embute o app e as ferramentas.
- `build.sh` — gera `dist/PalcoPlay-Instalador.zip`.
- `CLAUDE.md` — notas de desenvolvimento (arquitetura, decisões, pendências).

## Compilar o instalador

As ferramentas de terceiros não ficam no repositório. Coloque em `bin/`:
`mpv.exe`, `vulkan-1.dll`, `yt-dlp.exe`, `deno.exe`, `msvcp140.dll`, `vcruntime140.dll`, `vcruntime140_1.dll`
(veja `app/LICENCAS.txt` para versões e origens). Depois, no Linux:

```bash
sudo apt-get install -y mono-devel binutils-mingw-w64-x86-64 zip
./build.sh
```

## Licenças

Usa mpv (GPL v2+), yt-dlp (Unlicense) e Deno (MIT), sem modificação; detalhes em `app/LICENCAS.txt`.
O PalcoPlay não tem ligação com o YouTube nem com o Google. Use respeitando os Termos de Serviço do YouTube.
