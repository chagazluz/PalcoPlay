using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("Instalador do PalcoPlay")]
[assembly: AssemblyProduct("PalcoPlay")]
[assembly: AssemblyDescription("Instalador do PalcoPlay")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

namespace PalcoPlaySetup
{
    static class Program
    {
        [STAThread]
        static int Main(string[] args)
        {
            // Modo silencioso: Instalar-PalcoPlay.exe /S [/D=pasta] [/SOMENTEARQUIVOS]
            string pasta = null; bool silencioso = false, soArquivos = false;
            foreach (var a in args)
            {
                if (a.Equals("/S", StringComparison.OrdinalIgnoreCase)) silencioso = true;
                else if (a.Equals("/SOMENTEARQUIVOS", StringComparison.OrdinalIgnoreCase)) soArquivos = true;
                else if (a.StartsWith("/D=", StringComparison.OrdinalIgnoreCase)) pasta = a.Substring(3).Trim('"');
            }
            if (silencioso)
            {
                try { Janela.Executar(Path.GetFullPath(pasta ?? @"C:\PalcoPlay"), !soArquivos, soArquivos, null); return 0; }
                catch (Exception ex) { Console.Error.WriteLine(ex.Message); return 1; }
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new Janela());
            return 0;
        }
    }

    class Janela : Form
    {
        static readonly Color Fundo = Color.FromArgb(24, 24, 32);
        static readonly Color Painel = Color.FromArgb(36, 36, 48);
        static readonly Color Texto = Color.FromArgb(235, 235, 240);
        static readonly Color Destaque = Color.FromArgb(220, 60, 60);

        TextBox txtPasta;
        CheckBox chkAtalho, chkAbrir;
        ProgressBar barra;
        Label lblStatus;
        Button btnInstalar, btnCancelar, btnAlterar;
        bool instalado = false, trabalhando = false;

        public Janela()
        {
            Text = "Instalar PalcoPlay";
            AutoScaleMode = AutoScaleMode.None;
            Font = new Font("Segoe UI", 9.75F);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(520, 330);
            BackColor = Fundo;
            ForeColor = Texto;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            var logo = new PictureBox { Location = new Point(20, 18), Size = new Size(64, 64), SizeMode = PictureBoxSizeMode.Zoom };
            try
            {
                using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("logo.png"))
                    if (s != null) logo.Image = Image.FromStream(new MemoryStream(Ler(s)));
            }
            catch { }
            Controls.Add(logo);

            Controls.Add(new Label { Text = "PalcoPlay", Font = new Font("Segoe UI", 18F, FontStyle.Bold), Location = new Point(96, 18), AutoSize = true, ForeColor = Texto });
            Controls.Add(new Label { Text = "Player do YouTube para eventos: sem anúncios, com fila,\náudio no som ou vídeo no telão.", Location = new Point(98, 54), Size = new Size(410, 40), ForeColor = Color.FromArgb(180, 180, 195) });

            Controls.Add(new Label { Text = "Instalar em:", Location = new Point(20, 108), AutoSize = true });
            txtPasta = new TextBox { Location = new Point(20, 130), Size = new Size(380, 26), Text = @"C:\PalcoPlay", BackColor = Painel, ForeColor = Texto, BorderStyle = BorderStyle.FixedSingle };
            Controls.Add(txtPasta);
            btnAlterar = Botao("Alterar...", new Point(408, 128), new Size(92, 30), false);
            btnAlterar.Click += delegate
            {
                using (var d = new FolderBrowserDialog { Description = "Escolha onde instalar o PalcoPlay (será criada a pasta PalcoPlay dentro dela)" })
                    if (d.ShowDialog(this) == DialogResult.OK) txtPasta.Text = Path.Combine(d.SelectedPath, "PalcoPlay");
            };
            Controls.Add(btnAlterar);

            chkAtalho = new CheckBox { Text = "Criar atalho na Área de Trabalho", Checked = true, Location = new Point(20, 170), AutoSize = true };
            chkAbrir = new CheckBox { Text = "Abrir o PalcoPlay ao terminar", Checked = true, Location = new Point(20, 196), AutoSize = true };
            Controls.Add(chkAtalho); Controls.Add(chkAbrir);

            barra = new ProgressBar { Location = new Point(20, 236), Size = new Size(480, 18), Maximum = 1000 };
            Controls.Add(barra);
            lblStatus = new Label { Location = new Point(20, 258), Size = new Size(480, 22), ForeColor = Color.FromArgb(180, 180, 195), Text = "Seu histórico, configurações e login do YouTube são mantidos ao atualizar." };
            Controls.Add(lblStatus);

            btnInstalar = Botao("Instalar", new Point(300, 286), new Size(100, 32), true);
            btnCancelar = Botao("Cancelar", new Point(408, 286), new Size(92, 32), false);
            btnInstalar.Click += delegate { if (instalado) Close(); else Instalar(); };
            btnCancelar.Click += delegate { Close(); };
            Controls.Add(btnInstalar); Controls.Add(btnCancelar);
            AcceptButton = btnInstalar;

            FormClosing += (s, e) => { if (trabalhando) e.Cancel = true; };

            // Telas com zoom (125%, 150%...): aumenta posicoes e tamanhos na mesma proporcao das letras
            float f = 1f;
            using (var g = CreateGraphics()) f = g.DpiX / 96f;
            if (f > 1.01f) Scale(new SizeF(f, f));
        }

        Button Botao(string t, Point p, Size z, bool principal)
        {
            var b = new Button { Text = t, Location = p, Size = z, FlatStyle = FlatStyle.Flat, ForeColor = Color.White, BackColor = principal ? Destaque : Painel, Cursor = Cursors.Hand };
            b.FlatAppearance.BorderColor = principal ? Destaque : Color.FromArgb(70, 70, 90);
            return b;
        }

        static byte[] Ler(Stream s) { var m = new MemoryStream(); s.CopyTo(m); return m.ToArray(); }

        static bool PalcoPlayAberto()
        {
            Mutex m;
            if (Mutex.TryOpenExisting(@"Global\PalcoPlayApp", out m)) { m.Dispose(); return true; }
            return false;
        }

        void Status(string t, int p)
        {
            if (InvokeRequired) { BeginInvoke(new Action(() => Status(t, p))); return; }
            if (t != null) lblStatus.Text = t;
            if (p >= 0) barra.Value = Math.Min(barra.Maximum, p);
        }

        void Instalar()
        {
            string pasta = txtPasta.Text.Trim();
            try { pasta = Path.GetFullPath(pasta); }
            catch { MessageBox.Show(this, "Pasta inválida.", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }

            while (PalcoPlayAberto())
            {
                var r = MessageBox.Show(this, "O PalcoPlay está aberto neste computador.\nFeche o PalcoPlay e clique em Repetir.", Text, MessageBoxButtons.RetryCancel, MessageBoxIcon.Information);
                if (r != DialogResult.Retry) return;
            }

            bool atalho = chkAtalho.Checked;
            trabalhando = true;
            btnInstalar.Enabled = btnCancelar.Enabled = btnAlterar.Enabled = txtPasta.Enabled = chkAtalho.Enabled = false;
            var t = new Thread(() =>
            {
                string erro = null;
                try { Executar(pasta, atalho, false, Status); }
                catch (UnauthorizedAccessException) { erro = "Sem permissão para gravar em:\n" + pasta + "\n\nEscolha outra pasta (por exemplo, dentro de Documentos)."; }
                catch (Exception ex) { erro = ex.Message; }
                BeginInvoke(new Action(() => Terminou(pasta, erro)));
            });
            t.IsBackground = true;
            t.Start();
        }

        public static void Executar(string pasta, bool atalho, bool soArquivos, Action<string, int> rep)
        {
            Action<string, int> Status = (t, p) => { if (rep != null) rep(t, p); };
            Directory.CreateDirectory(pasta);
            var asm = Assembly.GetExecutingAssembly();
            using (var s = asm.GetManifestResourceStream("payload.zip"))
            using (var zip = new ZipArchive(s, ZipArchiveMode.Read))
            {
                long total = 0, feito = 0;
                foreach (var e in zip.Entries) total += e.Length;
                foreach (var e in zip.Entries)
                {
                    string destino = Path.GetFullPath(Path.Combine(pasta, e.FullName));
                    if (!destino.StartsWith(pasta.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase)) continue;
                    if (e.FullName.EndsWith("/")) { Directory.CreateDirectory(destino); continue; }
                    Directory.CreateDirectory(Path.GetDirectoryName(destino));
                    Status("Copiando " + e.FullName.Replace('/', '\\') + "...", -1);
                    string tmp = destino + ".novo";
                    using (var de = e.Open())
                    using (var fo = File.Create(tmp))
                    {
                        var buf = new byte[1 << 20];
                        int n;
                        while ((n = de.Read(buf, 0, buf.Length)) > 0)
                        {
                            fo.Write(buf, 0, n);
                            feito += n;
                            Status(null, (int)(feito * 900 / Math.Max(1, total)));
                        }
                    }
                    if (File.Exists(destino)) File.Delete(destino);
                    File.Move(tmp, destino);
                }
            }

            string desinst = Path.Combine(pasta, "Desinstalar PalcoPlay.ps1");
            File.WriteAllText(desinst, ScriptDesinstalar(), new UTF8Encoding(true));
            if (soArquivos) return;

            Status("Criando atalhos...", 920);
            string vbs = Path.Combine(pasta, "Abrir PalcoPlay.vbs");
            string ico = Path.Combine(pasta, "PalcoPlay.ico");
            string menu = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "PalcoPlay.lnk");
            CriarAtalho(menu, vbs, ico, pasta);
            string mesa = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), "PalcoPlay.lnk");
            if (atalho) CriarAtalho(mesa, vbs, ico, pasta);

            Status("Registrando desinstalador...", 960);
            using (var k = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Uninstall\PalcoPlay"))
            {
                k.SetValue("DisplayName", "PalcoPlay");
                k.SetValue("DisplayIcon", ico);
                k.SetValue("DisplayVersion", "1.0");
                k.SetValue("Publisher", "PalcoPlay");
                k.SetValue("InstallLocation", pasta);
                k.SetValue("UninstallString", "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + desinst + "\"");
                k.SetValue("NoModify", 1, RegistryValueKind.DWord);
                k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                k.SetValue("EstimatedSize", 190000, RegistryValueKind.DWord);
            }
            Status("Pronto!", 1000);
        }

        static void CriarAtalho(string lnk, string vbs, string ico, string pasta)
        {
            Type t = Type.GetTypeFromProgID("WScript.Shell");
            dynamic sh = Activator.CreateInstance(t);
            dynamic a = sh.CreateShortcut(lnk);
            a.TargetPath = Path.Combine(Environment.SystemDirectory, "wscript.exe");
            a.Arguments = "\"" + vbs + "\"";
            a.WorkingDirectory = pasta;
            a.IconLocation = ico + ",0";
            a.Description = "PalcoPlay - player do YouTube para eventos";
            a.Save();
        }

        static string ScriptDesinstalar()
        {
            return
@"Add-Type -AssemblyName System.Windows.Forms
$pasta = $PSScriptRoot
$r = [System.Windows.Forms.MessageBox]::Show(""Remover o PalcoPlay deste computador?`n`nTambém serão apagados o histórico, as configurações e o login do YouTube salvos em:`n$pasta"", 'Desinstalar PalcoPlay', 'YesNo', 'Question')
if ($r -ne 'Yes') { exit }
$m = $null
if ([System.Threading.Mutex]::TryOpenExisting('Global\PalcoPlayApp', [ref]$m)) {
    [System.Windows.Forms.MessageBox]::Show('Feche o PalcoPlay antes de desinstalar.', 'Desinstalar PalcoPlay') | Out-Null; exit
}
Get-CimInstance Win32_Process -Filter ""Name='mpv.exe'"" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'pipe\\PalcoPlay_' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-CimInstance Win32_Process -Filter ""Name='msedge.exe'"" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*perfil-youtube*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 500
foreach ($l in @([Environment]::GetFolderPath('DesktopDirectory'), [Environment]::GetFolderPath('Programs'))) {
    $f = Join-Path $l 'PalcoPlay.lnk'
    if (Test-Path $f) { Remove-Item $f -Force -ErrorAction SilentlyContinue }
}
Remove-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\PalcoPlay' -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $env:TEMP 'PalcoPlayCache') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item $pasta -Recurse -Force -ErrorAction SilentlyContinue
if (Test-Path $pasta) { [System.Windows.Forms.MessageBox]::Show(""Alguns arquivos não puderam ser apagados. Apague a pasta manualmente:`n$pasta"", 'Desinstalar PalcoPlay') | Out-Null }
else { [System.Windows.Forms.MessageBox]::Show('PalcoPlay removido.', 'Desinstalar PalcoPlay') | Out-Null }
";
        }

        void Terminou(string pasta, string erro)
        {
            trabalhando = false;
            if (erro != null)
            {
                Status("Não foi possível instalar.", 0);
                MessageBox.Show(this, "Não foi possível instalar o PalcoPlay.\n\n" + erro, Text, MessageBoxButtons.OK, MessageBoxIcon.Error);
                btnInstalar.Enabled = btnCancelar.Enabled = btnAlterar.Enabled = txtPasta.Enabled = chkAtalho.Enabled = true;
                return;
            }
            instalado = true;
            Status("PalcoPlay instalado em " + pasta, 1000);
            btnInstalar.Text = "Concluir";
            btnInstalar.Enabled = true;
            if (chkAbrir.Checked)
            {
                try
                {
                    Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "wscript.exe"), "\"" + Path.Combine(pasta, "Abrir PalcoPlay.vbs") + "\"") { WorkingDirectory = pasta, UseShellExecute = false });
                }
                catch { }
                Close();
            }
        }
    }
}
