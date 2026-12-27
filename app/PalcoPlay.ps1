# =====================================================================
#  PalcoPlay - toca videos do YouTube no som e no telao, sem propaganda,
#  com fila, pre-carregamento (cache) e funcionamento sem internet depois
#  de carregado.  Usa: mpv (player) + yt-dlp (busca o video).
# =====================================================================
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Text;
public class PPWin {
  [DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s);
  // Nao some quando alguem usa o "Espiar" da barra de tarefas / area de trabalho
  public static void SemEspiar(IntPtr h) { int v = 1; DwmSetWindowAttribute(h, 12, ref v, 4); DwmSetWindowAttribute(h, 11, ref v, 4); }
  [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] static extern IntPtr SetWindowLongPtr(IntPtr h, int i, IntPtr v);
  [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr h, int i);
  // Janela "dona" invisivel: janelas com dona nao aparecem na barra de tarefas
  public static void SetDona(IntPtr h, IntPtr dona) { if (GetWindowLongPtr(h, -8) != dona) SetWindowLongPtr(h, -8, dona); }
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  public static IntPtr FindMpv(int pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows(delegate (IntPtr h, IntPtr l) {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) { StringBuilder sb = new StringBuilder(64); GetClassName(h, sb, 64); if (sb.ToString() == "mpv") { found = h; return false; } }
      return true; }, IntPtr.Zero);
    return found;
  }
  // Sem botao na barra de tarefas (janela de ferramenta)
  public static void SemBarra(IntPtr h) { int ex = GetWindowLong(h, -20); ex = (ex | 0x80) & ~0x40000; SetWindowLong(h, -20, ex); }
}
"@
# Identidade propria na barra de tarefas (mostra a logo do PalcoPlay, nao a do PowerShell)
[void][PPWin]::SetCurrentProcessExplicitAppUserModelID('PalcoPlay.App')

$AppName   = 'PalcoPlay'
$Base      = $PSScriptRoot
$CfgFile   = Join-Path $Base 'config.json'
$IconFile  = Join-Path $Base 'PalcoPlay.ico'
$LogoFile  = Join-Path $Base 'logo.png'
$CacheRoot = Join-Path $env:TEMP 'PalcoPlayCache'
$HistDir   = Join-Path $Base 'historico'

$criado = $false
$script:Mutex = New-Object System.Threading.Mutex($true, 'Global\PalcoPlayApp', [ref]$criado)
if (-not $criado) { [System.Windows.Forms.MessageBox]::Show('O PalcoPlay já está aberto.', $AppName) | Out-Null; exit }

function Find-Tool($nome) {
    $loc = Join-Path $Base "bin\$nome"
    if (Test-Path $loc) { return $loc }
    $pk =Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    $f = Get-ChildItem $pk -Recurse -Filter $nome -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($f) { return $f.FullName }
    $c = Get-Command $nome -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    return $null
}
$Mpv = Find-Tool 'mpv.exe'; $YtDlp = Find-Tool 'yt-dlp.exe'; $Deno = Find-Tool 'deno.exe'
$JsOpt = $(if ($Deno) { "--js-runtimes ""deno:$Deno""" } else { '' })
function Remove-Pasta($p) { try { if ([IO.Directory]::Exists($p)) { [IO.Directory]::Delete($p, $true) } } catch {} }
if (-not $Mpv -or -not $YtDlp) {
    [System.Windows.Forms.MessageBox]::Show("Não encontrei o mpv ou o yt-dlp.`nReinstale o PalcoPlay pelo instalador, ou instale com:`nwinget install mpv-player.mpv-CI.MSVC`nwinget install yt-dlp.yt-dlp", $AppName) | Out-Null
    exit
}
# Fecha videos que sobraram de uma vez em que o PalcoPlay foi fechado a forca
try {
    Get-CimInstance Win32_Process -Filter "Name='mpv.exe'" -ErrorAction Stop | Where-Object { $_.CommandLine -match 'pipe\\PalcoPlay_' } | ForEach-Object {
        if (-not (Get-Process -Id $_.ParentProcessId -ErrorAction SilentlyContinue)) { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    Start-Sleep -Milliseconds 300
} catch {}
Remove-Pasta $CacheRoot
New-Item -ItemType Directory -Force $CacheRoot | Out-Null

# ---------- Configuracao ----------
$script:Cfg = [pscustomobject]@{ Telao = ''; Espelho = ''; YtDlpChecado = ''; YtDlpTentado = ''; Volume = 80; Auto = $true; Qualidade = 1080 }
if (Test-Path $CfgFile) {
    try { $c = Get-Content $CfgFile -Raw | ConvertFrom-Json; foreach ($p in $c.PSObject.Properties) { $script:Cfg | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force } } catch {}
}
function Save-Cfg { try { $script:Cfg | ConvertTo-Json | Set-Content $CfgFile -Encoding UTF8 } catch {} }

# ---------- Log completo (C:\PalcoPlay\logs, um arquivo por dia, guarda 15 dias) ----------
$LogDir = Join-Path $Base 'logs'
function Write-Log($msg) {
    try {
        New-Item -ItemType Directory -Force $LogDir | Out-Null
        [IO.File]::AppendAllText((Join-Path $LogDir ((Get-Date).ToString('yyyy-MM-dd') + '.log')), "$((Get-Date).ToString('HH:mm:ss.fff'))  $msg`r`n", (New-Object Text.UTF8Encoding($false)))
    } catch {}
}
try { Get-ChildItem $LogDir -ErrorAction Stop | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-15) } | Remove-Item -ErrorAction SilentlyContinue } catch {}

# ---------- Confirmacao "nao sou robo" (perfil proprio do Edge, so do PalcoPlay) ----------
$PerfilYT   = Join-Path $Base 'perfil-youtube'
$CookieFile = Join-Path $PerfilYT 'cookies.txt'
$EdgeExe    = @("${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
function Get-YtArgs {
    $a = $JsOpt
    if (Test-Path $CookieFile) { $a += " --cookies ""$CookieFile""" }
    return $a
}
function Stop-EdgePerfil {
    Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'perfil-youtube' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
# Mostra a janela de confirmacao. Retorna $true se o YouTube voltou a liberar.
function Confirm-Robo {
    Write-Log 'ROBO: abrindo tela de confirmacao'
    if (-not $EdgeExe) { Show-Aviso 'Para confirmar, o PalcoPlay precisa do Microsoft Edge, que não foi encontrado.'; return $false }
    $d = New-Object System.Windows.Forms.Form
    $d.Text = 'PalcoPlay - Confirmar que não é robô'; $d.ClientSize = New-Object System.Drawing.Size(520, 290)
    $d.FormBorderStyle = 'FixedDialog'; $d.MaximizeBox = $false; $d.MinimizeBox = $false; $d.StartPosition = 'CenterParent'
    $d.BackColor = $cFundo; $d.ForeColor = $cTexto; $d.Font = $fonte; $d.TopMost = $true
    if (Test-Path $IconFile) { try { $d.Icon = New-Object System.Drawing.Icon($IconFile) } catch {} }
    $l = New-Object System.Windows.Forms.Label; $l.Location = '16,14'; $l.Size = '490,190'
    $l.Text = "O YouTube pediu para confirmar que quem está usando não é um robô.`n`n1. Clique em 'Abrir o YouTube'.`n2. Na janela que abrir, clique em 'Fazer login' e entre numa conta Google (de preferência uma conta só da igreja/mídia).`n3. Se aparecer alguma verificação, resolva. Dê play em qualquer vídeo por alguns segundos.`n4. Volte aqui e clique em 'Pronto, já confirmei'.`n`nO login fica guardado só neste computador, dentro da pasta do PalcoPlay."
    $d.Controls.Add($l)
    $b1 = New-Object System.Windows.Forms.Button; $b1.Text = 'Abrir o YouTube'; $b1.Location = '16,226'; $b1.Size = '150,40'
    $b2 = New-Object System.Windows.Forms.Button; $b2.Text = 'Pronto, já confirmei'; $b2.Location = '176,226'; $b2.Size = '190,40'
    $b3 = New-Object System.Windows.Forms.Button; $b3.Text = 'Agora não'; $b3.Location = '376,226'; $b3.Size = '128,40'
    foreach ($b in $b1, $b2, $b3) { $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0; $b.ForeColor = [System.Drawing.Color]::White; $b.BackColor = $cBotao; $d.Controls.Add($b) }
    $b1.BackColor = $cLaranja; $b2.BackColor = $cVerde
    $b1.Add_Click({
        New-Item -ItemType Directory -Force $PerfilYT | Out-Null
        Start-Process $EdgeExe -ArgumentList "--user-data-dir=""$PerfilYT"" --no-first-run --no-default-browser-check --window-size=1100,800 --app=https://www.youtube.com/"
        Write-Log 'ROBO: YouTube aberto no Edge (perfil PalcoPlay)'
    })
    $b2.Add_Click({ $d.Tag = 'ok'; $d.Close() })
    $b3.Add_Click({ $d.Tag = 'nao'; $d.Close() })
    [void]$d.ShowDialog($form)
    if ($d.Tag -ne 'ok') { Write-Log 'ROBO: usuario cancelou'; Stop-EdgePerfil; return $false }
    $form.Cursor = 'WaitCursor'
    try {
        Stop-EdgePerfil; Start-Sleep -Milliseconds 1500
        $r = Invoke-Hidden $YtDlp "--cookies-from-browser ""edge:$PerfilYT\Default"" --cookies ""$CookieFile"" $JsOpt --skip-download --get-title --no-warnings ""https://www.youtube.com/watch?v=jNQXAC9IVRw""" 90
        Write-Log "ROBO: teste depois da confirmacao -> codigo $($r.Code) | $($r.Out.Trim()) | $($r.Err.Trim())"
        if ($r.Code -eq 0) { $script:Bloqueado = $false; [System.Windows.Forms.MessageBox]::Show('Confirmado! O YouTube voltou a liberar os vídeos.', $AppName) | Out-Null; return $true }
        Show-Aviso "O YouTube ainda não liberou.`nConfira se o login foi feito na janela do YouTube e tente de novo.`n`nDetalhe: $(($r.Err -split "`n")[0])"
        return $false
    } finally { $form.Cursor = 'Default' }
}

# ---------- Estado ----------
$script:Sel = $null; $script:Results = @()
$script:Queue = New-Object System.Collections.ArrayList
$script:Cur = $null; $script:Nxt = $null; $script:Pre = $null; $script:Seq = 0; $script:Vista = 'busca'
$script:Mode = 'none'; $script:Busy = $false; $script:Dragging = $false; $script:TickN = 0
$script:Thumbs = @{}; $script:Bloqueado = $false; $script:AvisandoRobo = $false
$telasLog = ([System.Windows.Forms.Screen]::AllScreens | ForEach-Object { "$($_.DeviceName) $($_.Bounds.Width)x$($_.Bounds.Height)" }) -join ', '
Write-Log "===== PalcoPlay aberto | yt-dlp: $YtDlp | deno: $Deno | login YouTube: $(Test-Path $CookieFile) | telas: $telasLog | telao: $($script:Cfg.Telao) | copia: $($script:Cfg.Espelho)"

function Format-Tempo($s) {
    if ($null -eq $s -or $s -lt 0) { return '--:--' }
    $t = [TimeSpan]::FromSeconds([math]::Floor([double]$s))
    if ($t.TotalHours -ge 1) { return $t.ToString('h\:mm\:ss') } else { return $t.ToString('mm\:ss') }
}
function Show-Aviso($m) { [System.Windows.Forms.MessageBox]::Show($m, $AppName, 'OK', 'Warning') | Out-Null }
function Ask-Sim($m) { return ([System.Windows.Forms.MessageBox]::Show($m, $AppName, 'YesNo', 'Question') -eq 'Yes') }

function Invoke-Hidden($exe, $argLine, $timeoutSec) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo $exe
    $psi.Arguments = $argLine; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8; $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $psi.EnvironmentVariables['PYTHONUTF8'] = '1'
    $p = [System.Diagnostics.Process]::Start($psi)
    try { $p.PriorityClass = 'BelowNormal' } catch {}
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $p.HasExited) {
        [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50
        if ($sw.Elapsed.TotalSeconds -gt $timeoutSec) { try { $p.Kill() } catch {}; break }
    }
    $p.WaitForExit(3000) | Out-Null
    [pscustomobject]@{ Code = $(if ($p.HasExited) { $p.ExitCode } else { -1 }); Out = $o.Result; Err = $e.Result }
}

# ---------- Telas (posicao real em pixels, sem a escala do Windows) ----------
Add-Type @'
using System; using System.Runtime.InteropServices;
public class TelaReal {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public int dmFields;
    public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public short dmLogPixels; public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettings(string dev, int mode, ref DEVMODE dm);
  public static int[] Get(string dev) {
    DEVMODE d = new DEVMODE(); d.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
    if (!EnumDisplaySettings(dev, -1, ref d)) return null;
    return new int[] { d.dmPositionX, d.dmPositionY, d.dmPelsWidth, d.dmPelsHeight };
  }
}
'@
# Segundo telao: janela preta em tela cheia que mostra uma copia ao vivo (miniatura do DWM) da janela do video.
# Nao decodifica o video de novo: a placa de video so copia a imagem, sempre sincronizada com o telao principal.
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing @'
using System; using System.Drawing; using System.Windows.Forms; using System.Runtime.InteropServices;
public class Espelho : Form {
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] struct PSIZE { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] struct PROPS { public int Flags; public RECT Dest; public RECT Src; public byte Opacity; public int Visible; public int SoCliente; }
  [DllImport("dwmapi.dll")] static extern int DwmRegisterThumbnail(IntPtr dest, IntPtr src, out IntPtr thumb);
  [DllImport("dwmapi.dll")] static extern int DwmUnregisterThumbnail(IntPtr thumb);
  [DllImport("dwmapi.dll")] static extern int DwmUpdateThumbnailProperties(IntPtr thumb, ref PROPS p);
  [DllImport("dwmapi.dll")] static extern int DwmQueryThumbnailSourceSize(IntPtr thumb, out PSIZE s);
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s);
  [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr depois, int x, int y, int w, int h2, uint f);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  IntPtr thumb = IntPtr.Zero, fonte = IntPtr.Zero;
  int px, py, pw, ph, sw, sh;
  bool fechar = false;
  public string Erro = null;
  public Espelho() {
    FormBorderStyle = FormBorderStyle.None; BackColor = Color.Black; ShowInTaskbar = false;
    StartPosition = FormStartPosition.Manual; Text = "PalcoPlay - telão 2"; Location = new Point(-4000, -4000); Size = new Size(64, 64);
    // Janela em pixels reais (mesmo com o zoom de 125%/150% do Windows), para a copia ficar nitida
    IntPtr antes = IntPtr.Zero;
    try { antes = SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch { }
    try { CreateHandle(); } finally { if (antes != IntPtr.Zero) { try { SetThreadDpiAwarenessContext(antes); } catch { } } }
    int v = 1; DwmSetWindowAttribute(Handle, 12, ref v, 4); DwmSetWindowAttribute(Handle, 11, ref v, 4); // nao some no "Espiar"
  }
  protected override bool ShowWithoutActivation { get { return true; } }
  protected override CreateParams CreateParams { get { CreateParams cp = base.CreateParams; cp.ExStyle |= 0x80 | 0x8 | 0x08000000; return cp; } }
  protected override void OnFormClosing(FormClosingEventArgs e) { if (!fechar) e.Cancel = true; base.OnFormClosing(e); }
  public void Fechar() { Soltar(); fechar = true; Close(); }
  void Soltar() { if (thumb != IntPtr.Zero) { DwmUnregisterThumbnail(thumb); thumb = IntPtr.Zero; } fonte = IntPtr.Zero; sw = 0; sh = 0; }
  public void Esconder() { Soltar(); if (IsWindowVisible(Handle)) ShowWindow(Handle, 0); }
  public bool Mostrar(int x, int y, int w, int h, IntPtr src) {
    if (!IsWindowVisible(Handle) || IsIconic(Handle)) { ShowWindow(Handle, 4); px = int.MinValue; }
    if (x != px || y != py || w != pw || h != ph) {
      SetWindowPos(Handle, new IntPtr(-1), x, y, w, h, 0x10 | 0x40); px = x; py = y; pw = w; ph = h; sw = 0;
    }
    if (src != fonte) {
      Soltar();
      int r = DwmRegisterThumbnail(Handle, src, out thumb);
      if (r != 0) { thumb = IntPtr.Zero; Erro = "DwmRegisterThumbnail 0x" + r.ToString("X"); return false; }
      fonte = src;
    }
    PSIZE s; DwmQueryThumbnailSourceSize(thumb, out s);
    if (s.X == sw && s.Y == sh) return true;   // nada mudou
    sw = s.X; sh = s.Y;
    // Mantem a proporcao do telao principal (faixas pretas se as telas forem diferentes)
    int dw = w, dh = h;
    if (s.X > 0 && s.Y > 0) { if ((long)w * s.Y > (long)h * s.X) dw = (int)((long)h * s.X / s.Y); else dh = (int)((long)w * s.Y / s.X); }
    PROPS p = new PROPS();
    p.Flags = 0x1 | 0x4 | 0x8 | 0x10;
    p.Dest.L = (w - dw) / 2; p.Dest.T = (h - dh) / 2; p.Dest.R = p.Dest.L + dw; p.Dest.B = p.Dest.T + dh;
    p.Opacity = 255; p.Visible = 1; p.SoCliente = 1;
    int u = DwmUpdateThumbnailProperties(thumb, ref p);
    if (u != 0) { Erro = "DwmUpdateThumbnailProperties 0x" + u.ToString("X"); return false; }
    return true;
  }
}
'@
$script:Espelho = $null
# Tela que recebe a copia do telao ($null = so um telao)
function Get-EspelhoScreen {
    if (-not $script:Cfg.Espelho) { return $null }
    $principal = (Get-TelaoScreen).DeviceName
    return [System.Windows.Forms.Screen]::AllScreens | Where-Object { $_.DeviceName -eq $script:Cfg.Espelho -and $_.DeviceName -ne $principal } | Select-Object -First 1
}
# Mostra/esconde a copia conforme o telao principal (chamado pelo relogio e ao trocar de modo)
function Update-Espelho {
    $s = Get-EspelhoScreen; $c = $script:Cur
    if ($s -and $c -and $script:Mode -eq 'video' -and $c.Proc -and -not $c.Proc.HasExited) {
        $h = Get-Hwnd $c
        if ($h -ne [IntPtr]::Zero) {
            try {
                if (-not $script:Espelho) { $script:Espelho = New-Object Espelho; Write-Log "ESPELHO: criado para $($s.DeviceName)" }
                $r = [TelaReal]::Get($s.DeviceName); if (-not $r) { $b = $s.Bounds; $r = @($b.X, $b.Y, $b.Width, $b.Height) }
                if (-not $script:Espelho.Mostrar($r[0], $r[1], $r[2], $r[3], $h) -and $script:Espelho.Erro -ne $script:EspelhoErro) {
                    $script:EspelhoErro = $script:Espelho.Erro; Write-Log "ESPELHO ERRO: $($script:Espelho.Erro)"
                }
            } catch { if ("$_" -ne $script:EspelhoErro) { $script:EspelhoErro = "$_"; Write-Log "ESPELHO ERRO: $_" } }
            return
        }
    }
    if ($script:Espelho) { $script:Espelho.Esconder() }
}
function Get-TelaoScreen {
    $all = [System.Windows.Forms.Screen]::AllScreens
    $s = $all | Where-Object { $_.DeviceName -eq $script:Cfg.Telao } | Select-Object -First 1
    if (-not $s) { $s = $all | Where-Object { -not $_.Primary } | Select-Object -First 1 }
    if (-not $s) { $s = $all[0] }
    return $s
}
# Numero da tela do telao para o mpv (mesma ordem da lista de telas do Windows)
function Get-TelaoIndex {
    $all = [System.Windows.Forms.Screen]::AllScreens
    $alvo = (Get-TelaoScreen).DeviceName
    for ($i = 0; $i -lt $all.Count; $i++) { if ($all[$i].DeviceName -eq $alvo) { return $i } }
    return 0
}
function Get-Geometry {
    $s = Get-TelaoScreen
    $r = [TelaReal]::Get($s.DeviceName)
    if (-not $r) { $b = $s.Bounds; $r = @($b.X, $b.Y, $b.Width, $b.Height) }
    $x = $(if ($r[0] -lt 0) { "+-$(-$r[0])" } else { "+$($r[0])" })
    $y = $(if ($r[1] -lt 0) { "+-$(-$r[1])" } else { "+$($r[1])" })
    return ('{0}x{1}{2}{3}' -f $r[2], $r[3], $x, $y)
}

# =====================================================================
#  PLAYERS (cada musica carregada e um mpv; o atual e o proximo)
# =====================================================================
$script:DonaWin = New-Object System.Windows.Forms.Form; $script:DonaWin.ShowInTaskbar = $false
$script:DonaHwnd = $script:DonaWin.Handle
function Open-Pipe($pl) {
    for ($i = 0; $i -lt 60; $i++) {
        if ($pl.Proc.HasExited) { return $false }
        try {
            $c = New-Object System.IO.Pipes.NamedPipeClientStream('.', $pl.PipeName, [System.IO.Pipes.PipeDirection]::InOut, [System.IO.Pipes.PipeOptions]::Asynchronous)
            $c.Connect(250)
            $pl.Pipe = $c
            $pl.Writer = New-Object System.IO.StreamWriter($c, (New-Object System.Text.UTF8Encoding($false)))
            $pl.Writer.AutoFlush = $true
            $pl.Reader = New-Object System.IO.StreamReader($c, [System.Text.Encoding]::UTF8)
            return $true
        } catch { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
    }
    return $false
}
function Invoke-Mpv($pl, [object[]]$cmd) {
    if (-not $pl -or -not $pl.Pipe -or -not $pl.Pipe.IsConnected) { return $null }
    $pl.Req++; $id = $pl.Req
    $json = @{ command = $cmd; request_id = $id } | ConvertTo-Json -Compress
    try {
        $pl.Writer.WriteLine($json)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 2000) {
            if (-not $pl.Pending) { $pl.Pending = $pl.Reader.ReadLineAsync() }
            $resta = [int](2000 - $sw.ElapsedMilliseconds); if ($resta -lt 1) { break }
            if (-not $pl.Pending.Wait($resta)) { break }
            $line = $pl.Pending.Result; $pl.Pending = $null
            if ($null -eq $line) { return $null }
            $o = $line | ConvertFrom-Json
            if ($o.PSObject.Properties['request_id'] -and $o.request_id -eq $id) { return $o }
        }
    } catch {}
    return $null
}
function Get-Prop($pl, $n) { $r = Invoke-Mpv $pl @('get_property', $n); if ($r -and $r.error -eq 'success') { return $r.data } return $null }
function Set-Prop($pl, $n, $v) { Invoke-Mpv $pl @('set_property', $n, $v) | Out-Null }

function Start-PlayerObj($item) {
    $script:Seq++
    $pipe  = "PalcoPlay_$($PID)_$($script:Seq)"
    $cache = Join-Path $CacheRoot "p$($script:Seq)"
    New-Item -ItemType Directory -Force $cache | Out-Null
    $a = @(
        '--no-config', '--idle=no', '--pause', '--keep-open=yes', '--keep-open-pause=yes',
        '--geometry=320x180+-4000+-4000', '--force-window=immediate', '--no-input-default-bindings', '--input-vo-keyboard=no', '--no-fs', "--fs-screen=$(Get-TelaoIndex)", "--screen=$(Get-TelaoIndex)", '--no-border', '--ontop',
        '--no-osc', '--osd-level=0', '--cursor-autohide=always', "--title=PalcoPlay - telão",
        '--hwdec=auto-safe', '--audio-buffer=1', "--volume=$([int]$trkVol.Value)", '--volume-max=100',
        '--cache=yes', '--cache-on-disk=yes', "--demuxer-cache-dir=$cache",
        '--demuxer-max-bytes=1500MiB', '--demuxer-readahead-secs=36000', '--cache-secs=36000',
        "--input-ipc-server=\\.\pipe\$pipe", "--script-opts=ytdl_hook-ytdl_path=$YtDlp,ytdl_hook-all_formats=no",
        "--ytdl-format=$(Get-Formato)", "--log-file=$(Join-Path $CacheRoot "mpv-$($script:Seq).log")",
        $item.Url
    )
    if ($Deno) { $a = @("--ytdl-raw-options-append=js-runtimes=deno:$Deno") + $a }
    if (Test-Path $CookieFile) { $a = @("--ytdl-raw-options-append=cookies=$CookieFile") + $a }
    Write-Log "CARREGAR #$($script:Seq): $($item.Title) | $($item.Url) | qualidade $([int]$script:Cfg.Qualidade)p | login YouTube: $(Test-Path $CookieFile)"
    $psi = New-Object System.Diagnostics.ProcessStartInfo $Mpv
    $psi.Arguments = ($a | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $pl = [pscustomobject]@{ Proc = [System.Diagnostics.Process]::Start($psi); PipeName = $pipe; Pipe = $null; Reader = $null; Writer = $null
                             Pending = $null; Req = 0; Item = $item; Cache = $cache; Loaded = $false; Pct = 0; Ended = $false; MaxPos = 0; Hwnd = [IntPtr]::Zero
                             N = $script:Seq; T0 = (Get-Date); LogFile = (Join-Path $CacheRoot "mpv-$($script:Seq).log"); TPlay = $null }
    Set-Prioridade $pl.Proc 'BelowNormal'
    if (-not (Open-Pipe $pl)) { Write-Log "ERRO #$($pl.N): o player nao abriu"; Stop-PlayerObj $pl; return $null }
    Hide-Win $pl
    return $pl
}
# Prioridade no processador: quem carrega (mpv + yt-dlp + Deno) fica abaixo; a musica tocando fica acima,
# para o carregamento da proxima nao engasgar o audio em PC mais fraco
function Set-Prioridade($proc, $classe) { try { if ($proc -and -not $proc.HasExited) { $proc.PriorityClass = $classe } } catch {} }
# Registra no log os engasgos de uma musica que tocou (lidos do log do mpv)
function Test-Travadas($pl) {
    if (-not $pl.TPlay) { return }
    try { $linhas = [IO.File]::ReadAllLines($pl.LogFile) } catch { return }
    $pc = @(); $net = @()
    foreach ($l in $linhas) {
        if ($l -notmatch '^\[\s*([\d.]+)\]') { continue }
        $t = $pl.T0.AddSeconds([double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture))
        if ($t -lt $pl.TPlay) { continue }
        if ($l -match '(?i)underrun') { $pc += $t.ToString('HH:mm:ss') }
        elseif ($l -match 'Enter buffering') { $net += $t.ToString('HH:mm:ss') }
    }
    if ($pc.Count -eq 0 -and $net.Count -eq 0) { return }
    Write-Log "TRAVOU #$($pl.N): $($pl.Item.Title) | engasgos do audio (PC ocupado): $($pc.Count) $($pc -join ' ') | pausas esperando a internet: $($net.Count) $($net -join ' ')"
    try {
        New-Item -ItemType Directory -Force $LogDir | Out-Null
        Copy-Item $pl.LogFile (Join-Path $LogDir ('travou-{0}-video{1}.log' -f (Get-Date).ToString('yyyy-MM-dd_HHmmss'), $pl.N)) -ErrorAction Stop
    } catch {}
}
# Resolucao maxima escolhida (sempre H.264, que a placa de video decodifica sem esforco)
function Get-Formato {
    $h = [int]$script:Cfg.Qualidade; if ($h -le 0) { $h = 1080 }
    return "bestvideo[height<=$h][vcodec^=avc1]+bestaudio[ext=m4a]/best[height<=$h][vcodec^=avc1]/best[height<=$h]/best"
}
# Janela do video: fica ESCONDIDA (sem botao na barra de tarefas, ninguem fecha por engano)
function Get-Hwnd($pl) {
    if ($pl.Hwnd -eq [IntPtr]::Zero -and $pl.Proc -and -not $pl.Proc.HasExited) {
        for ($i = 0; $i -lt 30 -and $pl.Hwnd -eq [IntPtr]::Zero; $i++) {
            $pl.Hwnd = [PPWin]::FindMpv($pl.Proc.Id)
            if ($pl.Hwnd -eq [IntPtr]::Zero) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
        }
        if ($pl.Hwnd -ne [IntPtr]::Zero) { [PPWin]::SetDona($pl.Hwnd, $script:DonaHwnd); [PPWin]::SemEspiar($pl.Hwnd); [PPWin]::ShowWindow($pl.Hwnd, 0) | Out-Null }
    }
    return $pl.Hwnd
}
function Hide-Win($pl) {
    if (-not $pl) { return }
    if (Get-Prop $pl 'fullscreen') { Set-Prop $pl 'fs' $false }
    $h = Get-Hwnd $pl; if ($h -ne [IntPtr]::Zero) { [PPWin]::ShowWindow($h, 0) | Out-Null }
}
# Chamado sempre pelo relogio: o mpv as vezes mostra a janela sozinho; aqui ela volta a se esconder
function Guard-Janelas {
    foreach ($p in $script:Cur, $script:Nxt, $script:Pre) {
        if (-not $p -or -not $p.Proc -or $p.Proc.HasExited) { continue }
        $h = Get-Hwnd $p; if ($h -eq [IntPtr]::Zero) { continue }
        [PPWin]::SetDona($h, $script:DonaHwnd)
        $deve = ($p -eq $script:Cur -and $script:Mode -eq 'video')
        if (-not $deve -and [PPWin]::IsWindowVisible($h)) { [PPWin]::ShowWindow($h, 0) | Out-Null }
        # Se minimizaram tudo (Win+D, "Mostrar area de trabalho"), o telao volta sozinho
        if ($deve -and (-not [PPWin]::IsWindowVisible($h) -or [PPWin]::IsIconic($h))) { [PPWin]::SemEspiar($h); [PPWin]::ShowWindow($h, 4) | Out-Null; Set-Prop $p 'fs' $true }
    }
    Update-Espelho
}
function Show-Win($pl) {
    if (-not $pl) { return }; $h = Get-Hwnd $pl
    if ($h -ne [IntPtr]::Zero) { [PPWin]::SetDona($h, $script:DonaHwnd); [PPWin]::SemEspiar($h); [PPWin]::ShowWindow($h, 5) | Out-Null }
}
function Stop-PlayerObj($pl) {
    if (-not $pl) { return }
    if ($pl.Proc -and -not $pl.Proc.HasExited) {
        Invoke-Mpv $pl @('quit') | Out-Null
        if (-not $pl.Proc.WaitForExit(2000)) { try { $pl.Proc.Kill() } catch {} }
    }
    Test-Travadas $pl; $pl.TPlay = $null
    if ($pl.Pipe) { try { $pl.Pipe.Dispose() } catch {} }
    $pl.Pipe = $null
    Remove-Pasta $pl.Cache
}

# Mantem carregados: o 1o da fila (atual) e o 2o (proximo)
function Sync-Players {
    $q = $script:Queue
    $w0 = $(if ($q.Count -gt 0) { $q[0] } else { $null })
    $w1 = $(if ($q.Count -gt 1) { $q[1] } else { $null })
    $pool = @($script:Cur, $script:Nxt) | Where-Object { $_ -and -not $_.Proc.HasExited }
    $nc = $null; $nn = $null
    foreach ($p in $pool) {
        if ($w0 -and $p.Item.Key -eq $w0.Key -and -not $nc) { $nc = $p }
        elseif ($w1 -and $p.Item.Key -eq $w1.Key -and -not $nn) { $nn = $p }
        else { Stop-PlayerObj $p }
    }
    # Aproveita a pre-carga do video que estava na previa
    $pre = $script:Pre
    if ($pre -and $pre.Proc.HasExited) { Stop-PlayerObj $pre; $pre = $null; $script:Pre = $null }
    if ($pre -and $w0 -and -not $nc -and $pre.Item.Id -eq $w0.Id) { $pre.Item = $w0; $nc = $pre; $pre = $null; $script:Pre = $null }
    if ($pre -and $w1 -and -not $nn -and $pre.Item.Id -eq $w1.Id) { $pre.Item = $w1; $nn = $pre; $pre = $null; $script:Pre = $null }
    # No maximo 2 videos carregados ao mesmo tempo (memoria)
    if ($pre -and $q.Count -ge 2) { Stop-PlayerObj $pre; $script:Pre = $null }
    if ($script:Cur -and $nc -ne $script:Cur -and $script:Mode -ne 'none') { $script:Mode = 'none' }
    if ($w0 -and -not $nc) { $nc = Start-PlayerObj $w0 }
    if ($w1 -and -not $nn) { $nn = Start-PlayerObj $w1 }
    $script:Cur = $nc; $script:Nxt = $nn
    Update-Fila; Update-Botoes
}

function Set-Mode($m) {
    $c = $script:Cur; if (-not $c) { return }
    switch ($m) {
        'audio' { Hide-Win $c; Set-Prop $c 'pause' $false }
        'video' {
            $ix = Get-TelaoIndex
            Set-Prop $c 'fs-screen' $ix; Set-Prop $c 'screen' $ix
            Show-Win $c; Set-Prop $c 'fs' $true; Set-Prop $c 'ontop' $true
            Start-Sleep -Milliseconds 150
            $dn = Get-Prop $c 'display-names'
            if ($dn -and @($dn)[0] -ne (Get-TelaoScreen).DeviceName) { Set-Prop $c 'fs' $false; Set-Prop $c 'fs' $true }
            Set-Prop $c 'pause' $false; $form.Activate()
        }
        'none'  { Set-Prop $c 'pause' $true; Hide-Win $c }
    }
    $c.Ended = $false
    if ($m -ne 'none') { Add-Historico $c.Item; Set-Prioridade $c.Proc 'AboveNormal'; if (-not $c.TPlay) { $c.TPlay = Get-Date } }
    $script:Mode = $m; Update-Botoes; Update-Fila; Update-Espelho
    Write-Log "MODO: $m ($($c.Item.Title))"
}

# Passa para a proxima da fila (play = continua tocando no mesmo modo)
function Move-Next([bool]$play) {
    $mode = $script:Mode
    $old = $script:Cur
    if ($script:Queue.Count -gt 0) { $script:Queue.RemoveAt(0) }
    $script:Cur = $null; $script:Mode = 'none'
    if ($script:Nxt -and $script:Queue.Count -gt 0 -and $script:Nxt.Item.Key -eq $script:Queue[0].Key) { $script:Cur = $script:Nxt; $script:Nxt = $null }
    if ($script:Queue.Count -gt 0) {
        if (-not $script:Cur) { $script:Cur = Start-PlayerObj $script:Queue[0] }
        if ($play -and $script:Cur -and $mode -ne 'none') { Set-Mode $mode }
    }
    Stop-PlayerObj $old
    Sync-Players
}

function New-QItem($v) {
    [pscustomobject]@{ Key = [guid]::NewGuid().ToString(); Id = $v.Id; Title = $v.Title; Channel = $v.Channel; Duration = $v.Duration; Url = $v.Url; Retry = 0; Logged = $false }
}
function Ensure-Current {
    if ($script:Queue.Count -eq 0) {
        if (-not $script:Sel) { Show-Aviso 'Pesquise e escolha uma música primeiro.'; return $false }
        [void]$script:Queue.Add((New-QItem $script:Sel)); Sync-Players
    }
    if (-not $script:Cur) { Sync-Players }
    return [bool]$script:Cur
}
# Coloca um item como atual e toca
function Play-Now($item) {
    $tocando = ($script:Mode -ne 'none')
    if ($tocando -and -not (Ask-Sim 'Parar a música atual e tocar esta agora?')) { return }
    $mode = $(if ($tocando) { $script:Mode } else { 'audio' })
    if ($tocando -and $script:Queue.Count -gt 0) { $script:Queue.RemoveAt(0) }
    $i = -1; for ($k = 0; $k -lt $script:Queue.Count; $k++) { if ($script:Queue[$k].Key -eq $item.Key) { $i = $k } }
    if ($i -ge 0) { $script:Queue.RemoveAt($i) }
    $script:Queue.Insert(0, $item)
    $script:Mode = 'none'
    Sync-Players
    if ($script:Cur) { Set-Mode $mode }
}

# =====================================================================
#  JANELA
# =====================================================================
$cFundo  = [System.Drawing.Color]::FromArgb(24, 24, 30)
$cPainel = [System.Drawing.Color]::FromArgb(36, 36, 46)
$cLista  = [System.Drawing.Color]::FromArgb(44, 44, 56)
$cTexto  = [System.Drawing.Color]::FromArgb(236, 236, 242)
$cCinza  = [System.Drawing.Color]::FromArgb(160, 160, 175)
$cBotao  = [System.Drawing.Color]::FromArgb(62, 62, 80)
$cLaranja = [System.Drawing.Color]::FromArgb(240, 120, 20)
$cVerde  = [System.Drawing.Color]::FromArgb(40, 150, 70)
$cVermelho = [System.Drawing.Color]::FromArgb(200, 40, 70)

$fonte  = New-Object System.Drawing.Font('Segoe UI', 10)
$fonteB = New-Object System.Drawing.Font('Segoe UI', 10.5, [System.Drawing.FontStyle]::Bold)
$fonteT = New-Object System.Drawing.Font('Segoe UI', 18, [System.Drawing.FontStyle]::Bold)
$fonteP = New-Object System.Drawing.Font('Segoe UI', 8.5)

$form = New-Object System.Windows.Forms.Form
$form.Text = 'PalcoPlay'
$form.ClientSize = New-Object System.Drawing.Size(1180, 640)
$form.FormBorderStyle = 'FixedSingle'; $form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'; $form.Font = $fonte
$form.BackColor = $cFundo; $form.ForeColor = $cTexto
if (Test-Path $IconFile) { try { $form.Icon = New-Object System.Drawing.Icon($IconFile) } catch {} }

function New-Ctl($tipo, $x, $y, $w, $h, $texto, $pai) {
    $c = New-Object "System.Windows.Forms.$tipo"
    $c.Location = New-Object System.Drawing.Point($x, $y); $c.Size = New-Object System.Drawing.Size($w, $h)
    if ($texto) { $c.Text = $texto }
    if (-not $pai) { $pai = $form }
    $pai.Controls.Add($c); return $c
}
function New-Btn($x, $y, $w, $h, $texto, $cor, $pai) {
    $b = New-Ctl Button $x $y $w $h $texto $pai
    $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0
    if (-not $cor) { $cor = $cBotao }
    $b.BackColor = $cor; $b.ForeColor = [System.Drawing.Color]::White; $b.Cursor = 'Hand'
    $b.Tag = $cor
    return $b
}

# ----- Cabecalho -----
$picLogo = New-Ctl PictureBox 14 8 44 44 ''
$picLogo.SizeMode = 'Zoom'; if (Test-Path $LogoFile) { $picLogo.Image = [System.Drawing.Image]::FromFile($LogoFile) }
$lblNome = New-Ctl Label 64 6 220 36 'PalcoPlay'; $lblNome.Font = $fonteT
$lblSub = New-Ctl Label 66 38 400 18 'YouTube no som e no telão, sem propaganda e sem depender da internet'
$lblSub.Font = $fonteP; $lblSub.ForeColor = $cCinza
$lblQual = New-Ctl Label 470 20 74 22 'Qualidade:'; $lblQual.ForeColor = $cCinza
$cmbQual = New-Ctl ComboBox 544 16 136 28 ''
$cmbQual.DropDownStyle = 'DropDownList'; $cmbQual.BackColor = $cLista; $cmbQual.ForeColor = $cTexto; $cmbQual.FlatStyle = 'Flat'
$script:QualVals = @(1080, 720, 480)
[void]$cmbQual.Items.Add('1080p (Full HD)'); [void]$cmbQual.Items.Add('720p (HD)'); [void]$cmbQual.Items.Add('480p (leve)')
$qi = [array]::IndexOf($script:QualVals, [int]$script:Cfg.Qualidade); if ($qi -lt 0) { $qi = 0 }; $cmbQual.SelectedIndex = $qi
$cmbQual.Add_SelectedIndexChanged({ $script:Cfg.Qualidade = $script:QualVals[$cmbQual.SelectedIndex]; Save-Cfg })
$lblTela = New-Ctl Label 690 20 56 22 'Telão:'; $lblTela.ForeColor = $cCinza
$cmbTela = New-Ctl ComboBox 746 16 270 28 ''
$cmbTela.DropDownStyle = 'DropDownList'; $cmbTela.BackColor = $cLista; $cmbTela.ForeColor = $cTexto; $cmbTela.FlatStyle = 'Flat'
$btnAtualizar = New-Btn 1026 14 140 30 'Atualizar YouTube'

# ----- Pesquisa e resultados -----
$txtBusca = New-Ctl TextBox 14 68 440 30 ''
$txtBusca.Font = New-Object System.Drawing.Font('Segoe UI', 11.5); $txtBusca.BackColor = $cLista; $txtBusca.ForeColor = $cTexto; $txtBusca.BorderStyle = 'FixedSingle'
$btnBusca = New-Btn 460 67 100 30 'Pesquisar' $cLaranja
$btnHist = New-Btn 566 67 124 30 'Histórico de hoje'
$lblDicaBusca = New-Ctl Label 14 100 676 18 'Digite o nome da música, ou cole um link de vídeo ou de playlist do YouTube.'
$lblDicaBusca.Font = $fonteP; $lblDicaBusca.ForeColor = $cCinza

$imgRes = New-Object System.Windows.Forms.ImageList
$imgRes.ImageSize = New-Object System.Drawing.Size(64, 36); $imgRes.ColorDepth = 'Depth24Bit'
$lvRes = New-Ctl ListView 14 120 676 168 ''
$lvRes.View = 'Details'; $lvRes.FullRowSelect = $true; $lvRes.MultiSelect = $false; $lvRes.HideSelection = $false
$lvRes.SmallImageList = $imgRes; $lvRes.BackColor = $cLista; $lvRes.ForeColor = $cTexto; $lvRes.BorderStyle = 'None'; $lvRes.HeaderStyle = 'Nonclickable'
[void]$lvRes.Columns.Add('Título', 430); [void]$lvRes.Columns.Add('Canal', 150); [void]$lvRes.Columns.Add('Duração', 70)
$btnAddTodos = New-Btn 14 292 676 26 'Adicionar todos os resultados à fila'

# ----- Previa (direita) -----
$pic = New-Ctl PictureBox 704 68 462 260 ''
$pic.SizeMode = 'Zoom'; $pic.BackColor = [System.Drawing.Color]::Black
$lblTitulo = New-Ctl Label 704 332 462 40 'Pesquise uma música para ver a prévia.'
$lblTitulo.Font = $fonteB
$btnPrevia = New-Btn 704 374 150 34 'Prévia no YouTube'
$btnAddFila = New-Btn 860 374 150 34 '+ Adicionar à fila'
$btnTocarJa = New-Btn 1016 374 150 34 'Tocar agora' $cLaranja
$lblPreviaInfo = New-Ctl Label 704 410 462 18 'A prévia abre no site oficial e conta a visualização para o canal.'
$lblPreviaInfo.Font = $fonteP; $lblPreviaInfo.ForeColor = $cCinza

# ----- Fila -----
$lblFila = New-Ctl Label 14 322 300 22 'Fila'; $lblFila.Font = $fonteB
$lvFila = New-Ctl ListView 14 346 676 180 ''
$lvFila.View = 'Details'; $lvFila.FullRowSelect = $true; $lvFila.MultiSelect = $false; $lvFila.HideSelection = $false
$lvFila.BackColor = $cLista; $lvFila.ForeColor = $cTexto; $lvFila.BorderStyle = 'None'; $lvFila.HeaderStyle = 'Nonclickable'
[void]$lvFila.Columns.Add('#', 30); [void]$lvFila.Columns.Add('Título', 395); [void]$lvFila.Columns.Add('Duração', 70); [void]$lvFila.Columns.Add('Situação', 175)
$btnSubir = New-Btn 704 436 110 30 'Subir'
$btnDescer = New-Btn 820 436 110 30 'Descer'
$btnRemover = New-Btn 936 436 110 30 'Remover'
$btnLimpar = New-Btn 1052 436 114 30 'Limpar fila'
$chkAuto = New-Ctl CheckBox 704 474 462 24 'Ao terminar, tocar a próxima da fila automaticamente'
$chkAuto.Checked = [bool]$script:Cfg.Auto
$lblFilaInfo = New-Ctl Label 704 500 462 22 'A música atual e a próxima ficam carregadas.'
$lblFilaInfo.Font = $fonteP; $lblFilaInfo.ForeColor = $cCinza

# ----- Barra de controle (embaixo) -----
$bar = New-Object System.Windows.Forms.Panel
$bar.Location = New-Object System.Drawing.Point(0, 532); $bar.Size = New-Object System.Drawing.Size(1180, 108); $bar.BackColor = $cPainel
$form.Controls.Add($bar)
$lblAgora = New-Ctl Label 14 6 760 22 'Fila vazia. Pesquise e adicione músicas.' $bar; $lblAgora.Font = $fonteB
$lblCache = New-Ctl Label 780 8 386 20 '' $bar; $lblCache.TextAlign = 'TopRight'
$trkPos = New-Ctl TrackBar 6 28 1060 30 '' $bar
$trkPos.AutoSize = $false; $trkPos.Height = 30; $trkPos.Minimum = 0; $trkPos.Maximum = 1000; $trkPos.TickStyle = 'None'; $trkPos.BackColor = $cPainel
$lblTempo = New-Ctl Label 1070 32 100 22 '--:-- / --:--' $bar
$btnAudio = New-Btn 14 64 180 38 '♪  Tocar só o áudio' $null $bar
$btnTelao = New-Btn 200 64 200 38 '▶  Projetar no telão' $null $bar
$btnPausa = New-Btn 406 64 110 38 'Pausar' $null $bar
$btnProx = New-Btn 522 64 110 38 'Próxima  »' $null $bar
$btnParar = New-Btn 638 64 100 38 'Parar' $null $bar
$btnSuave = New-Btn 744 64 140 38 'Encerrar suave' $null $bar
foreach ($b in $btnAudio, $btnTelao) { $b.Font = $fonteB }
$lblVol = New-Ctl Label 900 62 260 18 '' $bar; $lblVol.ForeColor = $cCinza
$trkVol = New-Ctl TrackBar 894 78 276 30 '' $bar
$trkVol.AutoSize = $false; $trkVol.Height = 28; $trkVol.Minimum = 0; $trkVol.Maximum = 100; $trkVol.TickStyle = 'None'; $trkVol.BackColor = $cPainel
$trkVol.Value = [math]::Max(0, [math]::Min(100, [int]$script:Cfg.Volume))
$lblVol.Text = "Volume: $($trkVol.Value)%"

# ---------- Telas ----------
# Cada opcao da lista: telao principal + (opcional) segunda tela que recebe a copia
$script:Telas = @()
function Fill-Telas {
    $cmbTela.Items.Clear(); $script:Telas = @(); $i = 1; $extras = @()
    foreach ($s in [System.Windows.Forms.Screen]::AllScreens) {
        $rr = [TelaReal]::Get($s.DeviceName); if (-not $rr) { $rr = @(0, 0, $s.Bounds.Width, $s.Bounds.Height) }
        [void]$cmbTela.Items.Add("Tela $i - $($rr[2])x$($rr[3])" + $(if ($s.Primary) { ' (principal)' } else { '' }))
        $script:Telas += [pscustomobject]@{ Telao = $s.DeviceName; Espelho = '' }
        if (-not $s.Primary) { $extras += [pscustomobject]@{ N = $i; Dev = $s.DeviceName } }
        $i++
    }
    # Com 2 ou mais telas alem da principal: opcao de projetar em duas ao mesmo tempo
    for ($a = 0; $a -lt $extras.Count; $a++) {
        for ($b = $a + 1; $b -lt $extras.Count; $b++) {
            [void]$cmbTela.Items.Add("Telas $($extras[$a].N) e $($extras[$b].N) (as duas juntas)")
            $script:Telas += [pscustomobject]@{ Telao = $extras[$a].Dev; Espelho = $extras[$b].Dev }
        }
    }
    $atual = (Get-TelaoScreen).DeviceName; $esp = $(if (Get-EspelhoScreen) { $script:Cfg.Espelho } else { '' })
    $idx = 0
    for ($k = 0; $k -lt $script:Telas.Count; $k++) { if ($script:Telas[$k].Telao -eq $atual -and $script:Telas[$k].Espelho -eq $esp) { $idx = $k } }
    $cmbTela.SelectedIndex = $idx
}
Fill-Telas
$cmbTela.Add_SelectedIndexChanged({
    $op = $script:Telas[$cmbTela.SelectedIndex]
    $script:Cfg.Telao = $op.Telao; $script:Cfg.Espelho = $op.Espelho; Save-Cfg
    Write-Log "TELAS: telao $($op.Telao)$(if ($op.Espelho) { " + copia em $($op.Espelho)" })"
    foreach ($p in $script:Cur, $script:Nxt, $script:Pre) { if ($p) { Set-Prop $p 'fs-screen' (Get-TelaoIndex); Set-Prop $p 'screen' (Get-TelaoIndex) } }; if ($script:Mode -eq 'video') { Set-Mode 'video' }
})

# ---------- Atualizacao visual ----------
function Update-Botoes {
    $temCur = [bool]$script:Cur
    $tocando = $script:Mode -ne 'none'
    $temSel = [bool]$script:Sel
    $btnPrevia.Enabled = $temSel; $btnAddFila.Enabled = $temSel; $btnTocarJa.Enabled = $temSel
    $btnAddTodos.Enabled = ($lvRes.Items.Count -gt 0)
    $btnAudio.Enabled = $temCur -or $temSel; $btnTelao.Enabled = $temCur -or $temSel
    $btnPausa.Enabled = $tocando; $btnParar.Enabled = $tocando; $btnSuave.Enabled = $tocando
    $btnProx.Enabled = ($script:Queue.Count -gt 0)
    $trkPos.Enabled = $temCur
    $btnTelao.Text = $(if ($script:Mode -eq 'video') { '■  Tirar do telão' } else { '▶  Projetar no telão' })
    $btnTelao.BackColor = $(if ($script:Mode -eq 'video') { $cVermelho } else { $cBotao })
    $btnAudio.BackColor = $(if ($script:Mode -eq 'audio') { $cVerde } else { $cBotao })
    foreach ($b in $btnPrevia, $btnAddFila, $btnTocarJa, $btnAddTodos, $btnPausa, $btnParar, $btnSuave, $btnProx) {
        $b.BackColor = $(if ($b.Enabled) { $b.Tag } else { $cPainel })
    }
}

function Get-Situacao($i) {
    if ($i -eq 0 -and $script:Cur) {
        $p = $script:Cur
        $carga = $(if (-not $p.Loaded) { 'carregando...' } elseif ($p.Pct -ge 100) { 'pronto 100%' } else { "carregando $($p.Pct)%" })
        $estado = switch ($script:Mode) { 'audio' { 'Tocando (áudio)' } 'video' { 'No telão' } default { 'Atual' } }
        return "$estado · $carga"
    }
    if ($i -eq 1 -and $script:Nxt) {
        $p = $script:Nxt
        $carga = $(if (-not $p.Loaded) { 'carregando...' } elseif ($p.Pct -ge 100) { 'pronta 100%' } else { "$($p.Pct)%" })
        return "Próxima · $carga"
    }
    return 'Na fila'
}
function Update-Fila {
    $sel = $(if ($lvFila.SelectedIndices.Count -gt 0) { $lvFila.SelectedIndices[0] } else { -1 })
    $lvFila.BeginUpdate()
    if ($lvFila.Items.Count -ne $script:Queue.Count) {
        $lvFila.Items.Clear()
        for ($i = 0; $i -lt $script:Queue.Count; $i++) {
            $it = New-Object System.Windows.Forms.ListViewItem([string]($i + 1))
            [void]$it.SubItems.Add(''); [void]$it.SubItems.Add(''); [void]$it.SubItems.Add('')
            [void]$lvFila.Items.Add($it)
        }
    }
    for ($i = 0; $i -lt $script:Queue.Count; $i++) {
        $q = $script:Queue[$i]; $it = $lvFila.Items[$i]
        $it.Text = [string]($i + 1); $it.SubItems[1].Text = [string]$q.Title; $it.SubItems[2].Text = (Format-Tempo $q.Duration)
        $it.SubItems[3].Text = (Get-Situacao $i)
        $it.ForeColor = $(if ($i -eq 0) { $cLaranja } else { $cTexto })
    }
    $lvFila.EndUpdate()
    if ($sel -ge 0 -and $sel -lt $lvFila.Items.Count) { $lvFila.Items[$sel].Selected = $true }
    $lblFila.Text = "Fila ($($script:Queue.Count))"
    if ($script:Queue.Count -eq 0) { $lblAgora.Text = 'Fila vazia. Pesquise e adicione músicas.'; $lblCache.Text = ''; $lblTempo.Text = '--:-- / --:--'; $trkPos.Value = 0 }
    else { $lblAgora.Text = "Agora: $($script:Queue[0].Title)" }
}

# ---------- Pesquisa ----------
function Get-Thumb($id) {
    if ($script:Thumbs.ContainsKey($id)) { return $script:Thumbs[$id] }
    try {
        $wc = New-Object System.Net.WebClient
        $bytes = $wc.DownloadData("https://i.ytimg.com/vi/$id/mqdefault.jpg")
        $img = [System.Drawing.Image]::FromStream((New-Object System.IO.MemoryStream(, $bytes)))
        $script:Thumbs[$id] = $img; return $img
    } catch { return $null }
}
function Show-Selecionado($v) {
    $script:Sel = $v
    $lblTitulo.Text = "$($v.Title)`n$($v.Channel)$(if ($v.Duration) { '  ·  ' + (Format-Tempo $v.Duration) })"
    $pic.Image = Get-Thumb $v.Id
    Update-Botoes
}
function Get-VideoId($t) {
    $m = [regex]::Match($t, '(?:v=|youtu\.be/|shorts/|embed/|live/)([A-Za-z0-9_-]{11})')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}
function Add-Resultado($v) {
    $it = New-Object System.Windows.Forms.ListViewItem([string]$v.Title)
    [void]$it.SubItems.Add([string]$(if ($v.PSObject.Properties['Show']) { $v.Show } else { $v.Channel })); [void]$it.SubItems.Add((Format-Tempo $v.Duration))
    $it.Tag = $v; $it.ImageKey = $v.Id
    [void]$lvRes.Items.Add($it)
}
function Search-YouTube {
    $q = $txtBusca.Text.Trim(); if (-not $q) { return }
    $form.Cursor = 'WaitCursor'; $btnBusca.Enabled = $false; $btnBusca.Text = 'Buscando...'
    try {
        $script:Vista = 'busca'; Set-Abas
        $lvRes.Items.Clear(); $script:Sel = $null
        $isLista = $q -match '[?&]list=([A-Za-z0-9_-]+)'
        $id = Get-VideoId $q
        if ($id -and -not $isLista) {
            $url = "https://www.youtube.com/watch?v=$id"; $t = $id; $ch = ''
            try { $o = Invoke-RestMethod ("https://www.youtube.com/oembed?format=json&url=" + [uri]::EscapeDataString($url)) -TimeoutSec 10; $t = $o.title; $ch = $o.author_name } catch {}
            Add-Resultado ([pscustomobject]@{ Id = $id; Title = $t; Channel = $ch; Duration = $null; Url = $url })
        } else {
            if ($isLista) { $alvo = "https://www.youtube.com/playlist?list=$($Matches[1])"; $tempo = 90 }
            else { $alvo = "ytsearch15:$($q -replace '"', '')"; $tempo = 40 }
            Write-Log "BUSCA: $q"
            $r = Invoke-Hidden $YtDlp "`"$alvo`" --flat-playlist -j --no-warnings $(Get-YtArgs)" $tempo
            if ($r.Err -match 'not a bot') {
                Write-Log "BUSCA bloqueada (robo): $($r.Err.Trim())"
                if (Ask-Sim "O YouTube pediu para confirmar que você não é um robô.`n`nConfirmar agora?") {
                    if (Confirm-Robo) { $r = Invoke-Hidden $YtDlp "`"$alvo`" --flat-playlist -j --no-warnings $(Get-YtArgs)" $tempo }
                }
            }
            foreach ($line in ($r.Out -split "`n")) {
                if (-not $line.Trim()) { continue }
                try { $j = $line | ConvertFrom-Json } catch { continue }
                if (-not $j.id -or $j.id.Length -ne 11) { continue }
                Add-Resultado ([pscustomobject]@{ Id = $j.id; Title = $j.title; Channel = $(if ($j.channel) { $j.channel } else { $j.uploader }); Duration = $j.duration; Url = "https://www.youtube.com/watch?v=$($j.id)" })
            }
            $det = $(if ($lvRes.Items.Count -eq 0) { ' | ' + $r.Err.Trim() } else { '' })
            Write-Log "BUSCA resultado: $($lvRes.Items.Count) itens, codigo $($r.Code)$det"
            if ($lvRes.Items.Count -eq 0) { Show-Aviso "Nada encontrado. Verifique a internet ou clique em Atualizar YouTube.`n`n$($r.Err)"; return }
            if ($isLista) { $lblDicaBusca.Text = "Playlist com $($lvRes.Items.Count) vídeos. Use 'Adicionar todos os resultados à fila'." }
            else { $lblDicaBusca.Text = 'Clique num resultado para ver a prévia. Duplo clique adiciona à fila.' }
        }
        $lvRes.Items[0].Selected = $true
        Update-Botoes
        $script:UltimaBusca = @($lvRes.Items | ForEach-Object { $_.Tag })
        Load-Thumbs
    } finally { $form.Cursor = 'Default'; $btnBusca.Enabled = $true; $btnBusca.Text = 'Pesquisar' }
}

function Load-Thumbs {
    foreach ($it in @($lvRes.Items)) {
        $img = Get-Thumb $it.Tag.Id
        if ($img -and -not $imgRes.Images.ContainsKey($it.Tag.Id)) { $imgRes.Images.Add($it.Tag.Id, $img) }
        [System.Windows.Forms.Application]::DoEvents()
    }
    $lvRes.Invalidate()
}

# ---------- Historico de tocadas no dia ----------
# Um arquivo de texto por dia: cada linha = "hora | duracao | titulo | endereco"
function Get-HistFile { Join-Path $HistDir ((Get-Date).ToString('yyyy-MM-dd') + '.txt') }
function Get-Historico {
    $f = Get-HistFile; $lista = New-Object System.Collections.ArrayList
    if (-not (Test-Path $f)) { return ,$lista }
    foreach ($l in [IO.File]::ReadAllLines($f, [Text.Encoding]::UTF8)) {
        $p = $l -split ' \| '; if ($p.Count -lt 4) { continue }
        $url = $p[-1].Trim(); $id = Get-VideoId $url; if (-not $id) { continue }
        $d = $null; try { $d = [TimeSpan]::Parse($(if ($p[1].Split(':').Count -eq 2) { '0:' + $p[1] } else { $p[1] })).TotalSeconds } catch {}
        [void]$lista.Add([pscustomobject]@{ Hora = $p[0].Trim(); Id = $id; Title = ($p[2..($p.Count - 2)] -join ' | '); Channel = ''; Duration = $d; Url = $url })
    }
    return ,$lista
}
function Add-Historico($item) {
    if (-not $item -or $item.Logged) { return }
    $item.Logged = $true
    try {
        New-Item -ItemType Directory -Force $HistDir | Out-Null
        $tit = ([string]$item.Title) -replace '[\r\n]+', ' '
        $linha = '{0} | {1} | {2} | {3}' -f (Get-Date).ToString('HH:mm'), (Format-Tempo $item.Duration), $tit, $item.Url
        [IO.File]::AppendAllText((Get-HistFile), $linha + "`r`n", (New-Object Text.UTF8Encoding($true)))
        if ($script:Vista -eq 'hist') { Show-Historico }
    } catch {}
}function Show-Historico {
    $script:Vista = 'hist'; Set-Abas
    $lvRes.Items.Clear(); $script:Sel = $null
    $h = (Get-Historico).ToArray(); [array]::Reverse($h)
    foreach ($v in $h) {
        Add-Resultado ([pscustomobject]@{ Id = $v.Id; Title = $v.Title; Channel = $v.Channel; Duration = $v.Duration; Url = $v.Url; Show = "Tocada às $($v.Hora)" })
    }
    $lblDicaBusca.Text = $(if ($h.Count) { "Tocadas hoje: $($h.Count). Clique para ver, duplo clique coloca de novo na fila." } else { 'Nada tocado hoje ainda.' })
    if ($lvRes.Items.Count) { $lvRes.Items[0].Selected = $true }
    Update-Botoes; Load-Thumbs
}
$script:UltimaBusca = @()
function Set-Abas {
    if ($script:Vista -eq 'hist') { $btnHist.Text = '← Pesquisa'; $btnHist.BackColor = $cLaranja; $lvRes.Columns[1].Text = 'Hora' }
    else { $btnHist.Text = 'Histórico de hoje'; $btnHist.BackColor = $cBotao; $lvRes.Columns[1].Text = 'Canal' }
}
$btnHist.Add_Click({
    if ($script:Vista -eq 'hist') {
        $script:Vista = 'busca'; Set-Abas; $lvRes.Items.Clear(); $script:Sel = $null
        foreach ($v in $script:UltimaBusca) { Add-Resultado $v }
        $lblDicaBusca.Text = 'Clique num resultado para ver a prévia. Duplo clique adiciona à fila.'
        if ($lvRes.Items.Count) { $lvRes.Items[0].Selected = $true }; Update-Botoes; Load-Thumbs
    } else {
        if ($script:Vista -eq 'busca') { $script:UltimaBusca = @($lvRes.Items | ForEach-Object { $_.Tag }) }
        Show-Historico
    }
})
# Limpa historicos com mais de 30 dias
try { Get-ChildItem $HistDir -ErrorAction Stop | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } | Remove-Item -ErrorAction SilentlyContinue } catch {}

# ---------- Pre-carga: o video escolhido ja comeca a carregar escondido ----------
# (assim "Tocar" / "Projetar" sai quase na hora; nunca passa de 2 videos carregados)
$preTimer = New-Object System.Windows.Forms.Timer
$preTimer.Interval = 2500
$preTimer.Add_Tick({
    $preTimer.Stop()
    $v = $script:Sel; if (-not $v -or $script:Bloqueado) { return }
    if ($script:Queue.Count -ge 2) { return }
    foreach ($p in $script:Cur, $script:Nxt, $script:Pre) { if ($p -and $p.Item.Id -eq $v.Id) { return } }
    if ($script:Pre) { Stop-PlayerObj $script:Pre; $script:Pre = $null }
    $script:Pre = Start-PlayerObj (New-QItem $v)
})
$lvRes.Add_SelectedIndexChanged({ $preTimer.Stop(); if ($script:Sel) { $preTimer.Start() } })

$btnBusca.Add_Click({ Search-YouTube })
$txtBusca.Add_KeyDown({ if ($_.KeyCode -eq 'Enter') { $_.SuppressKeyPress = $true; Search-YouTube } })
$lvRes.Add_SelectedIndexChanged({ if ($lvRes.SelectedItems.Count -gt 0) { Show-Selecionado $lvRes.SelectedItems[0].Tag } })
$lvRes.Add_DoubleClick({ if ($script:Sel) { [void]$script:Queue.Add((New-QItem $script:Sel)); Sync-Players } })
$btnPrevia.Add_Click({ if ($script:Sel) { Start-Process $script:Sel.Url } })
$btnAddFila.Add_Click({ if ($script:Sel) { [void]$script:Queue.Add((New-QItem $script:Sel)); Sync-Players } })
$btnAddTodos.Add_Click({ foreach ($it in $lvRes.Items) { [void]$script:Queue.Add((New-QItem $it.Tag)) }; Sync-Players })
$btnTocarJa.Add_Click({ if ($script:Sel) { Play-Now (New-QItem $script:Sel) } })

# ---------- Fila ----------
function Get-FilaSel { if ($lvFila.SelectedIndices.Count -gt 0) { return $lvFila.SelectedIndices[0] } return -1 }
function Select-Fila($i) { if ($i -ge 0 -and $i -lt $lvFila.Items.Count) { $lvFila.SelectedIndices.Clear(); $lvFila.Items[$i].Selected = $true } }
function Swap-Fila($a, $b) { $t = $script:Queue[$a]; $script:Queue[$a] = $script:Queue[$b]; $script:Queue[$b] = $t }
$btnSubir.Add_Click({
    $i = Get-FilaSel; if ($i -le 0) { return }
    if ($i -eq 1 -and $script:Mode -ne 'none') { Show-Aviso 'A primeira música está tocando. Para trocar, use "Próxima" ou dê duplo clique na música.'; return }
    Swap-Fila $i ($i - 1); Sync-Players; Select-Fila ($i - 1)
})
$btnDescer.Add_Click({
    $i = Get-FilaSel; if ($i -lt 0 -or $i -ge $script:Queue.Count - 1) { return }
    if ($i -eq 0 -and $script:Mode -ne 'none') { Show-Aviso 'Esta música está tocando agora.'; return }
    Swap-Fila $i ($i + 1); Sync-Players; Select-Fila ($i + 1)
})
$btnRemover.Add_Click({
    $i = Get-FilaSel; if ($i -lt 0) { return }
    if ($i -eq 0 -and $script:Mode -ne 'none' -and -not (Ask-Sim 'Esta música está tocando. Parar e remover?')) { return }
    $script:Queue.RemoveAt($i); Sync-Players; Select-Fila ([math]::Min($i, $script:Queue.Count - 1))
})
$btnLimpar.Add_Click({
    if ($script:Queue.Count -eq 0) { return }
    $msg = 'Limpar toda a fila?' + $(if ($script:Mode -ne 'none') { ' A música atual vai parar.' } else { '' })
    if (-not (Ask-Sim $msg)) { return }
    $script:Queue.Clear(); $script:Mode = 'none'; Sync-Players
})
$lvFila.Add_DoubleClick({ $i = Get-FilaSel; if ($i -gt 0) { Play-Now $script:Queue[$i] } elseif ($i -eq 0 -and $script:Mode -eq 'none') { Set-Mode 'audio' } })
$chkAuto.Add_CheckedChanged({ $script:Cfg.Auto = $chkAuto.Checked; Save-Cfg })

# ---------- Controles ----------
$btnAudio.Add_Click({ if (Ensure-Current) { Set-Mode 'audio' } })
$btnTelao.Add_Click({
    if ($script:Mode -eq 'video') { Hide-Win $script:Cur; $script:Mode = 'audio'; Update-Espelho; Update-Botoes; Update-Fila; return }
    if (Ensure-Current) { Set-Mode 'video' }
})
$btnPausa.Add_Click({ Invoke-Mpv $script:Cur @('cycle', 'pause') | Out-Null })
function Stop-Tocar { if ($script:Cur) { Set-Mode 'none'; Invoke-Mpv $script:Cur @('seek', 0, 'absolute') | Out-Null } }
$btnParar.Add_Click({ Stop-Tocar })
$btnProx.Add_Click({ Move-Next ($script:Mode -ne 'none') })
$btnSuave.Add_Click({
    $script:Busy = $true
    try {
        $v = [int]$trkVol.Value
        for ($x = $v; $x -ge 0; $x -= 2) { Set-Prop $script:Cur 'volume' $x; [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 70 }
        Stop-Tocar
        Set-Prop $script:Cur 'volume' $v
    } finally { $script:Busy = $false }
})
$trkVol.Add_ValueChanged({
    $lblVol.Text = "Volume: $($trkVol.Value)%"
    foreach ($p in $script:Cur, $script:Nxt, $script:Pre) { if ($p) { Set-Prop $p 'volume' ([int]$trkVol.Value) } }
    $script:Cfg.Volume = [int]$trkVol.Value
})
$trkPos.Add_MouseDown({ $script:Dragging = $true })
$trkPos.Add_MouseUp({ $script:Dragging = $false; if ($script:Cur) { Invoke-Mpv $script:Cur @('seek', ($trkPos.Value / 10.0), 'absolute-percent') | Out-Null } })

$btnAtualizar.Add_Click({
    $form.Cursor = 'WaitCursor'; $btnAtualizar.Enabled = $false; $btnAtualizar.Text = 'Atualizando...'
    try {
        # Se a atualizacao automatica estiver rodando, espera ela terminar (no maximo 1 minuto)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($script:AutoUpd -and -not $script:AutoUpd.P.HasExited -and $sw.Elapsed.TotalSeconds -lt 60) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
        Test-AutoAtualizar
        $antes = (Invoke-Hidden $YtDlp '--version' 20).Out.Trim()
        $r = $null
        # yt-dlp da pasta bin (PCs instalados pelo instalador): ele mesmo baixa a versao nova do GitHub oficial.
        # yt-dlp instalado pelo winget (PC onde o app foi criado): atualiza pelo winget; se falhar, tenta o -U.
        $daPastaBin = $YtDlp.StartsWith((Join-Path $Base 'bin'), [StringComparison]::OrdinalIgnoreCase)
        if (-not $daPastaBin -and (Get-Command winget -ErrorAction SilentlyContinue)) {
            $r = Invoke-Hidden 'winget' 'upgrade --id yt-dlp.yt-dlp -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity' 300
            Write-Log "ATUALIZAR: winget -> codigo $($r.Code)"
        }
        $depois = (Invoke-Hidden $YtDlp '--version' 20).Out.Trim()
        if ($daPastaBin -or $depois -eq $antes) {
            $r = Invoke-Hidden $YtDlp '-U --update-to stable --no-warnings' 300
            Write-Log "ATUALIZAR: yt-dlp -U -> codigo $($r.Code) | $($r.Out.Trim()) | $($r.Err.Trim())"
            $depois = (Invoke-Hidden $YtDlp '--version' 20).Out.Trim()
        }
        Write-Log "ATUALIZAR: yt-dlp $antes -> $depois ($YtDlp)"
        if ($depois -and -not ($r -and $r.Code -ne 0)) { $script:Cfg.YtDlpChecado = (Get-Date).ToString('yyyy-MM-dd HH:mm'); Save-Cfg }
        if (-not $depois) {
            Show-Aviso "A atualização falhou e o componente do YouTube (yt-dlp) não respondeu.`nReinstale o PalcoPlay pelo instalador.`n`nArquivo: $YtDlp"
        } elseif ($depois -ne $antes) {
            [System.Windows.Forms.MessageBox]::Show("Componente do YouTube (yt-dlp) atualizado:`n$antes  →  $depois", $AppName) | Out-Null
        } elseif ($r -and $r.Code -ne 0) {
            $msg = (($r.Err + "`n" + $r.Out).Trim() -split "`n" | Select-Object -Last 3) -join "`n"
            Show-Aviso "Não foi possível atualizar o componente do YouTube (yt-dlp, versão $antes).`nVerifique a internet e tente de novo.`n`n$msg"
        } else {
            [System.Windows.Forms.MessageBox]::Show("O componente do YouTube (yt-dlp) já está na versão mais nova: $depois.", $AppName) | Out-Null
        }
    } finally { $form.Cursor = 'Default'; $btnAtualizar.Enabled = $true; $btnAtualizar.Text = 'Atualizar YouTube' }
})

# ---------- Atualizacao automatica do yt-dlp (a cada 3 dias, em segundo plano) ----------
# So o yt-dlp da pasta bin (PCs instalados pelo instalador). Sem internet: tenta de novo no dia seguinte.
$script:AutoUpd = $null
function Get-DataCfg($t) { try { return [datetime]::ParseExact([string]$t, 'yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } catch { return [datetime]::MinValue } }
function Start-AutoAtualizar {
    if ($script:AutoUpd -or -not $YtDlp.StartsWith((Join-Path $Base 'bin'), [StringComparison]::OrdinalIgnoreCase)) { return }
    $agora = Get-Date
    if (($agora - (Get-DataCfg $script:Cfg.YtDlpChecado)).TotalDays -lt 3) { return }
    if (($agora - (Get-DataCfg $script:Cfg.YtDlpTentado)).TotalHours -lt 20) { return }
    $script:Cfg.YtDlpTentado = $agora.ToString('yyyy-MM-dd HH:mm'); Save-Cfg
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo $YtDlp
        $psi.Arguments = '-U --update-to stable --no-warnings'; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8; $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
        $psi.EnvironmentVariables['PYTHONUTF8'] = '1'
        $p = [System.Diagnostics.Process]::Start($psi)
        try { $p.PriorityClass = 'BelowNormal' } catch {}
        $script:AutoUpd = [pscustomobject]@{ P = $p; O = $p.StandardOutput.ReadToEndAsync(); E = $p.StandardError.ReadToEndAsync(); T0 = $agora }
        Write-Log 'AUTO-ATUALIZAR: verificando versao nova do yt-dlp'
    } catch { Write-Log "AUTO-ATUALIZAR ERRO: $_" }
}
# Chamado pelo relogio: quando o yt-dlp -U termina, registra o resultado
function Test-AutoAtualizar {
    $u = $script:AutoUpd; if (-not $u) { return }
    if (-not $u.P.HasExited) {
        if (((Get-Date) - $u.T0).TotalMinutes -gt 5) { try { $u.P.Kill() } catch {}; Write-Log 'AUTO-ATUALIZAR: demorou demais, cancelado'; $script:AutoUpd = $null }
        return
    }
    $txt = (($u.O.Result + "`n" + $u.E.Result) -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | '
    Write-Log "AUTO-ATUALIZAR: codigo $($u.P.ExitCode) | $txt"
    if ($u.P.ExitCode -eq 0) { $script:Cfg.YtDlpChecado = (Get-Date).ToString('yyyy-MM-dd HH:mm'); Save-Cfg }
    $script:AutoUpd = $null
}

# ---------- Atualizacao periodica ----------
function Get-Pct($pl, $dur) {
    $st = Get-Prop $pl 'demuxer-cache-state'
    if ($st -and $st.eof) { return 100 }
    $ct = Get-Prop $pl 'demuxer-cache-time'
    if ($ct -and $dur -gt 0) { return [math]::Min(99, [int]($ct / $dur * 100)) }
    return 0
}
# Musica que nao carregou (YouTube recusou, sem internet...): tenta de novo 1 vez, depois tira da fila
function Get-ErrosMpv($pl) {
    try { return @([IO.File]::ReadAllLines($pl.LogFile) | Where-Object { $_ -match '\]\[(e|f)\]' -and $_ -notmatch 'auto_profiles' } | ForEach-Object { $_ -replace '^\[\s*[\d.]+\]', '' }) } catch { return @() }
}
function Handle-Falha($pl) {
    $item = $pl.Item
    $erros = Get-ErrosMpv $pl
    $robo = [bool]($erros -match 'not a bot')
    Write-Log "FALHA #$($pl.N): $($item.Title) | $($item.Url) | tentativa $($item.Retry) | depois de $([int]((Get-Date) - $pl.T0).TotalSeconds)s"
    foreach ($e in $erros | Select-Object -First 8) { Write-Log "    $e" }
    try {
        New-Item -ItemType Directory -Force $LogDir | Out-Null
        Copy-Item $pl.LogFile (Join-Path $LogDir ('falha-{0}-video{1}.log' -f (Get-Date).ToString('yyyy-MM-dd_HHmmss'), $pl.N)) -ErrorAction Stop
    } catch {}
    if ($robo) {
        # YouTube pediu "confirme que nao e robo": nao adianta tentar de novo; a musica fica na fila
        $script:Bloqueado = $true
        $eraAtual = ($script:Cur -eq $pl); $modo = $script:Mode
        if ($eraAtual) { $script:Cur = $null; $script:Mode = 'none' }
        if ($script:Nxt -eq $pl) { $script:Nxt = $null }
        Stop-PlayerObj $pl
        if ($script:AvisandoRobo) { return }
        $script:AvisandoRobo = $true
        try {
            $ok = $false
            if (Ask-Sim "O YouTube pediu para confirmar que você não é um robô e não liberou:`n$($item.Title)`n`nA música continua na fila. Confirmar agora?") { $ok = Confirm-Robo }
            if ($ok) {
                foreach ($p in $script:Cur, $script:Nxt, $script:Pre) { Stop-PlayerObj $p }
                $script:Cur = $null; $script:Nxt = $null; $script:Pre = $null
                Sync-Players
                if ($eraAtual -and $modo -ne 'none' -and $script:Cur) { Set-Mode $modo }
            } else { Update-Fila; Update-Botoes }
        } finally { $script:AvisandoRobo = $false }
        return
    }
    $eraAtual = ($script:Cur -eq $pl); $modo = $script:Mode
    if ($eraAtual) { $script:Cur = $null; $script:Mode = 'none' }
    if ($script:Nxt -eq $pl) { $script:Nxt = $null }
    Stop-PlayerObj $pl
    if ($item.Retry -lt 1) {
        $item.Retry++
        Sync-Players
        if ($eraAtual -and $modo -ne 'none' -and $script:Cur) { Set-Mode $modo }
        return
    }
    for ($k = $script:Queue.Count - 1; $k -ge 0; $k--) { if ($script:Queue[$k].Key -eq $item.Key) { $script:Queue.RemoveAt($k) } }
    Sync-Players
    if ($eraAtual -and $modo -ne 'none' -and $script:Cur -and $chkAuto.Checked) { Set-Mode $modo }
    Show-Aviso "Não foi possível carregar:`n$($item.Title)`n`nO YouTube recusou o vídeo ou a internet caiu. Ela foi tirada da fila.`nSe acontecer com vários vídeos, clique em 'Atualizar YouTube'."
}
function Handle-Exited($pl) {
    $cod = '?'; try { $cod = $pl.Proc.ExitCode } catch {}
    Write-Log "FECHOU #$($pl.N): $($pl.Item.Title) (carregado: $($pl.Loaded), codigo $cod)"
    if (-not $pl.Loaded) { Handle-Falha $pl; return }
    if ($script:Cur -eq $pl) { $script:Cur = $null; $script:Mode = 'none' }
    if ($script:Nxt -eq $pl) { $script:Nxt = $null }
    Stop-PlayerObj $pl
    Sync-Players
}
# O mpv avisa "fim do video" sem ter tocado nada quando o YouTube recusa o video (erro 403)
function Test-Falhou($pl) {
    if ($pl.MaxPos -ge 1) { return $false }
    if (-not (Get-Prop $pl 'eof-reached')) { return $false }
    $ct = Get-Prop $pl 'demuxer-cache-time'
    return ($null -eq $ct -or $ct -lt 1)
}
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 500
$timer.Add_Tick({
    if ($script:Busy) { return }
    $script:Busy = $true
    try {
        $script:TickN++
        Guard-Janelas
        Test-AutoAtualizar
        $c = $script:Cur
        if ($c) {
            if ($c.Proc.HasExited) { Handle-Exited $c; return }
            $dur = Get-Prop $c 'duration'
            if ($null -ne $dur) {
                if (-not $c.Loaded) { Write-Log "CARREGOU #$($c.N) em $([int]((Get-Date) - $c.T0).TotalSeconds)s: $($c.Item.Title) | $(Format-Tempo $dur) | video $(Get-Prop $c 'current-tracks/video/demux-h')p" }
                $c.Loaded = $true
                if ($script:Queue.Count -gt 0 -and -not $script:Queue[0].Duration) { $script:Queue[0].Duration = $dur }
                $c.Pct = Get-Pct $c $dur
                $lblCache.Text = $(if ($c.Pct -ge 100) { 'Carregada 100% - toca até o fim sem internet' } else { "Carregando $($c.Pct)% (precisa de internet até 100%)" })
                $lblCache.ForeColor = $(if ($c.Pct -ge 100) { [System.Drawing.Color]::LightGreen } else { [System.Drawing.Color]::Orange })
                $pos = Get-Prop $c 'time-pos'
                if ($null -ne $pos -and $pos -gt $c.MaxPos -and $pos -lt ($dur - 0.5)) { $c.MaxPos = $pos }
                if (Test-Falhou $c) { Handle-Falha $c; return }
                $lblTempo.Text = "$(Format-Tempo $pos) / $(Format-Tempo $dur)"
                if (-not $script:Dragging -and $null -ne $pos -and $dur -gt 0) { $trkPos.Value = [math]::Max(0, [math]::Min(1000, [int]($pos / $dur * 1000))) }
                $btnPausa.Text = $(if (Get-Prop $c 'pause') { 'Continuar' } else { 'Pausar' })
                if ((Get-Prop $c 'eof-reached') -and $script:Mode -ne 'none' -and -not $c.Ended) {
                    $c.Ended = $true
                    Move-Next $chkAuto.Checked
                    return
                }
            } else { $lblCache.Text = 'Carregando... (já pode tocar)'; $lblCache.ForeColor = [System.Drawing.Color]::Orange }
        }
        $n = $script:Nxt
        if ($n -and ($script:TickN % 3 -eq 0)) {
            if ($n.Proc.HasExited) { Handle-Exited $n; return }
            $d = Get-Prop $n 'duration'
            if ($null -ne $d) {
                if (-not $n.Loaded) { Write-Log "CARREGOU #$($n.N) em $([int]((Get-Date) - $n.T0).TotalSeconds)s (proxima): $($n.Item.Title) | $(Format-Tempo $d)" }
                $n.Loaded = $true; $n.Pct = Get-Pct $n $d
                if (Test-Falhou $n) { Handle-Falha $n; return }
                if ($script:Queue.Count -gt 1 -and -not $script:Queue[1].Duration) { $script:Queue[1].Duration = $d }
            }
        }
        if ($script:TickN % 2 -eq 0) { Update-Fila }
    } finally { $script:Busy = $false }
})
$timer.Start()

$form.Add_FormClosing({
    Write-Log 'PalcoPlay fechado'
    $timer.Stop(); Save-Cfg
    $preTimer.Stop(); Stop-PlayerObj $script:Cur; Stop-PlayerObj $script:Nxt; Stop-PlayerObj $script:Pre
    if ($script:Espelho) { try { $script:Espelho.Fechar() } catch {} }
    Remove-Pasta $CacheRoot
})
$form.Add_Shown({ Update-Botoes; Update-Fila; $txtBusca.Focus() })
$autoTimer = New-Object System.Windows.Forms.Timer
$autoTimer.Interval = 20000
$autoTimer.Add_Tick({ $autoTimer.Stop(); Start-AutoAtualizar })
$autoTimer.Start()

# ---------- Cabe em qualquer monitor ----------
# Se a area livre da tela (sem a barra de tarefas) for menor que a janela, encolhe tudo
# na mesma proporcao: posicoes, tamanhos, letras e colunas. Nunca fica botao fora da tela.
function Set-FonteEscala($ctl, $f) {
    foreach ($c in $ctl.Controls) {
        $c.Font = New-Object System.Drawing.Font($c.Font.FontFamily, [single][math]::Max(6.5, $c.Font.Size * $f), $c.Font.Style)
        if ($c -is [System.Windows.Forms.ListView]) { foreach ($col in $c.Columns) { $col.Width = [int]($col.Width * $f) } }
        if ($c.Controls.Count) { Set-FonteEscala $c $f }
    }
}
$wa = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position).WorkingArea
if ($env:PALCOPLAY_TELA_TESTE -match '^(\d+)x(\d+)$') { $wa = New-Object System.Drawing.Rectangle(0, 0, [int]$Matches[1], [int]$Matches[2]) }
$borda = $form.Size - $form.ClientSize
$fx = ($wa.Width - $borda.Width - 8) / $form.ClientSize.Width
$fy = ($wa.Height - $borda.Height - 8) / $form.ClientSize.Height
$fator = [math]::Min(1.0, [math]::Min($fx, $fy))
if ($fator -lt 1.0) {
    $fz = [math]::Max(0.6, $fator)
    Set-FonteEscala $form $fz
    $form.Scale((New-Object System.Drawing.SizeF([single]$fz, [single]$fz)))
    if ($fz -gt $fator) {
        # Tela pequena demais ate para isso: aparece barra de rolagem em vez de esconder botoes
        $form.AutoScroll = $true
        $form.ClientSize = New-Object System.Drawing.Size([int]($wa.Width - $borda.Width - 8), [int]($wa.Height - $borda.Height - 8))
    }
}
$form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point(($wa.X + [math]::Max(0, [int](($wa.Width - $form.Width) / 2))), ($wa.Y + [math]::Max(0, [int](($wa.Height - $form.Height) / 2))))

[void]$form.ShowDialog()
$script:Mutex.ReleaseMutex()
