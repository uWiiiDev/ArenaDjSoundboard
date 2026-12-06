using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace ArenaDJSoundboard
{
    internal static class Program
    {
        private static Mutex _singleInstanceMutex;

        [STAThread]
        private static void Main()
        {
            int port = GetConfiguredPort();
            bool createdNew;
            _singleInstanceMutex = new Mutex(true, "Local\\ArenaDJSoundboard_SingleInstance_" + port, out createdNew);

            if (!createdNew)
            {
                OpenUrl("http://localhost:" + port);
                return;
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            try
            {
                Application.Run(new TrayApplicationContext(port));
            }
            finally
            {
                try
                {
                    _singleInstanceMutex.ReleaseMutex();
                }
                catch
                {
                }
                _singleInstanceMutex.Dispose();
            }
        }

        internal static int GetConfiguredPort()
        {
            string envPort = Environment.GetEnvironmentVariable("PORT");
            int parsed;
            if (!string.IsNullOrEmpty(envPort) && int.TryParse(envPort, out parsed) && parsed > 0 && parsed < 65536)
            {
                return parsed;
            }
            return 8080;
        }

        internal static void OpenUrl(string url)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(url);
                psi.UseShellExecute = true;
                Process.Start(psi);
            }
            catch
            {
            }
        }
    }

    internal sealed class TrayApplicationContext : ApplicationContext
    {
        private readonly int _port;
        private readonly string _installDir;
        private readonly string _dataDir;
        private readonly string _logDir;
        private readonly string _logFile;
        private readonly string _localUrl;
        private readonly SynchronizationContext _uiContext;

        private readonly NotifyIcon _trayIcon;
        private readonly ContextMenuStrip _menu;

        private readonly object _logLock = new object();
        private StreamWriter _logWriter;
        private Process _serverProcess;
        private bool _userRequestedStop;
        private bool _isStarting;

        public TrayApplicationContext(int port)
        {
            _port = port;
            _installDir = AppDomain.CurrentDomain.BaseDirectory;
            _localUrl = "http://localhost:" + _port;
            _uiContext = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();

            string envData = Environment.GetEnvironmentVariable("ARENA_DJ_DATA_DIR");
            if (!string.IsNullOrEmpty(envData))
            {
                _dataDir = envData.Trim();
            }
            else
            {
                string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                _dataDir = Path.Combine(localAppData, "Arena DJ Soundboard");
            }
            _logDir = Path.Combine(_dataDir, "logs");
            _logFile = Path.Combine(_logDir, "server.log");

            _menu = new ContextMenuStrip();
            _menu.Opening += OnMenuOpening;

            _trayIcon = new NotifyIcon();
            _trayIcon.Text = "Arena DJ Soundboard";
            _trayIcon.ContextMenuStrip = _menu;
            _trayIcon.DoubleClick += delegate { OpenInBrowser(); };

            try
            {
                Icon appIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
                _trayIcon.Icon = appIcon ?? SystemIcons.Application;
            }
            catch
            {
                _trayIcon.Icon = SystemIcons.Application;
            }

            _trayIcon.Visible = true;
            RebuildMenu();
            StartServer(true);
        }

        private void OnMenuOpening(object sender, System.ComponentModel.CancelEventArgs e)
        {
            RebuildMenu();
        }

        private void RebuildMenu()
        {
            _menu.Items.Clear();

            bool managedRunning = IsServerRunning();
            bool listening = IsPortListening(_port);
            bool active = managedRunning || listening;
            string lanIp = GetLocalIPAddress();

            string statusText;
            if (_isStarting)
            {
                statusText = "Server startet auf Port " + _port + "...";
            }
            else if (managedRunning)
            {
                statusText = "\u25CF L\u00E4uft auf http://localhost:" + _port;
            }
            else if (listening)
            {
                statusText = "\u25CF Externer Server aktiv (Port " + _port + ")";
            }
            else
            {
                statusText = "\u25CB Server gestoppt";
            }

            ToolStripMenuItem statusItem = new ToolStripMenuItem(statusText);
            statusItem.Enabled = false;
            _menu.Items.Add(statusItem);

            if (active && !string.IsNullOrEmpty(lanIp))
            {
                ToolStripMenuItem wifiInfo = new ToolStripMenuItem("WLAN: http://" + lanIp + ":" + _port);
                wifiInfo.Enabled = false;
                _menu.Items.Add(wifiInfo);
            }

            _menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem openItem = new ToolStripMenuItem("Soundboard im Browser \u00F6ffnen");
            openItem.Font = new Font(openItem.Font, FontStyle.Bold);
            openItem.Click += delegate { OpenInBrowser(); };
            _menu.Items.Add(openItem);

            if (!string.IsNullOrEmpty(lanIp))
            {
                string wifiUrl = "http://" + lanIp + ":" + _port;
                ToolStripMenuItem copyItem = new ToolStripMenuItem("WLAN-URL kopieren (" + wifiUrl + ")");
                copyItem.Click += delegate
                {
                    try
                    {
                        Clipboard.SetText(wifiUrl);
                    }
                    catch
                    {
                    }
                };
                _menu.Items.Add(copyItem);
            }

            _menu.Items.Add(new ToolStripSeparator());

            if (managedRunning)
            {
                ToolStripMenuItem restartItem = new ToolStripMenuItem("Server neu starten");
                restartItem.Click += delegate
                {
                    StopServerSync();
                    StartServer(false);
                };
                _menu.Items.Add(restartItem);

                ToolStripMenuItem stopItem = new ToolStripMenuItem("Server stoppen");
                stopItem.Click += delegate
                {
                    StopServerSync();
                    UpdateTrayTooltip();
                };
                _menu.Items.Add(stopItem);
            }
            else if (!listening && !_isStarting)
            {
                ToolStripMenuItem startItem = new ToolStripMenuItem("Server starten");
                startItem.Click += delegate { StartServer(true); };
                _menu.Items.Add(startItem);
            }

            _menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem dataItem = new ToolStripMenuItem("Datenordner \u00F6ffnen (Musik & DB)");
            dataItem.Click += delegate { OpenDataFolder(); };
            _menu.Items.Add(dataItem);

            ToolStripMenuItem logItem = new ToolStripMenuItem("Server-Log anzeigen");
            logItem.Click += delegate { OpenLogFile(); };
            _menu.Items.Add(logItem);

            _menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem quitItem = new ToolStripMenuItem("Arena DJ Soundboard beenden");
            quitItem.Click += delegate { QuitApp(); };
            _menu.Items.Add(quitItem);
        }

        private void UpdateTrayTooltip()
        {
            string tip;
            if (_isStarting)
            {
                tip = "Arena DJ Soundboard (startet...)";
            }
            else if (IsServerRunning() || IsPortListening(_port))
            {
                tip = "Arena DJ Soundboard (Port " + _port + ")";
            }
            else
            {
                tip = "Arena DJ Soundboard (gestoppt)";
            }
            if (tip.Length > 63)
            {
                tip = tip.Substring(0, 63);
            }
            _trayIcon.Text = tip;
        }

        private void OpenInBrowser()
        {
            if (IsServerRunning() || IsPortListening(_port))
            {
                Program.OpenUrl(_localUrl);
            }
            else
            {
                StartServer(true);
            }
        }

        private void OpenDataFolder()
        {
            try
            {
                Directory.CreateDirectory(_dataDir);
                ProcessStartInfo psi = new ProcessStartInfo("explorer.exe", "\"" + _dataDir + "\"");
                psi.UseShellExecute = true;
                Process.Start(psi);
            }
            catch
            {
            }
        }

        private void OpenLogFile()
        {
            try
            {
                Directory.CreateDirectory(_logDir);
                if (!File.Exists(_logFile))
                {
                    File.WriteAllText(_logFile, "", Encoding.UTF8);
                }
                ProcessStartInfo psi = new ProcessStartInfo(_logFile);
                psi.UseShellExecute = true;
                Process.Start(psi);
            }
            catch
            {
            }
        }

        private void QuitApp()
        {
            StopServerSync();
            _trayIcon.Visible = false;
            _trayIcon.Dispose();
            ExitThread();
        }

        private bool IsServerRunning()
        {
            Process proc = _serverProcess;
            if (proc == null) return false;
            try
            {
                return !proc.HasExited;
            }
            catch
            {
                return false;
            }
        }

        private string ResolveServerScript()
        {
            string overrideScript = Path.Combine(Path.Combine(_dataDir, "app_override"), "server.py");
            if (File.Exists(overrideScript))
            {
                return overrideScript;
            }
            return Path.Combine(Path.Combine(_installDir, "app"), "server.py");
        }

        private void OpenLogWriter()
        {
            lock (_logLock)
            {
                CloseLogWriterLocked();
                try
                {
                    Directory.CreateDirectory(_logDir);
                    FileInfo fi = new FileInfo(_logFile);
                    if (fi.Exists && fi.Length > 5 * 1024 * 1024)
                    {
                        string backup = Path.Combine(_logDir, "server.log.old");
                        if (File.Exists(backup)) File.Delete(backup);
                        File.Move(_logFile, backup);
                    }
                    _logWriter = new StreamWriter(_logFile, true, new UTF8Encoding(false));
                    _logWriter.AutoFlush = true;
                    _logWriter.WriteLine("");
                    _logWriter.WriteLine("--- Arena DJ Soundboard Start (" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + ") ---");
                }
                catch
                {
                    _logWriter = null;
                }
            }
        }

        private void AppendLogLine(string line)
        {
            if (line == null) return;
            lock (_logLock)
            {
                if (_logWriter != null)
                {
                    try
                    {
                        _logWriter.WriteLine(line);
                    }
                    catch
                    {
                    }
                }
            }
        }

        private void CloseLogWriterLocked()
        {
            if (_logWriter != null)
            {
                try
                {
                    _logWriter.Dispose();
                }
                catch
                {
                }
                _logWriter = null;
            }
        }

        private void StartServer(bool openBrowserWhenReady)
        {
            if (IsServerRunning())
            {
                if (openBrowserWhenReady) Program.OpenUrl(_localUrl);
                return;
            }

            if (IsPortListening(_port))
            {
                UpdateTrayTooltip();
                if (openBrowserWhenReady) Program.OpenUrl(_localUrl);
                return;
            }

            string pythonBin = Path.Combine(Path.Combine(_installDir, "python"), "python.exe");
            string bundledBinDir = Path.Combine(_installDir, "bin");
            string serverScript = ResolveServerScript();

            if (!File.Exists(pythonBin))
            {
                MessageBox.Show(
                    "Eingebettetes Python wurde nicht gefunden:\n" + pythonBin,
                    "Arena DJ Soundboard",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
                return;
            }

            if (!File.Exists(serverScript))
            {
                MessageBox.Show(
                    "Server-Skript wurde nicht gefunden:\n" + serverScript,
                    "Arena DJ Soundboard",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
                return;
            }

            try
            {
                Directory.CreateDirectory(_dataDir);
            }
            catch
            {
            }

            OpenLogWriter();

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = pythonBin;
            psi.Arguments = "\"" + serverScript + "\"";
            psi.WorkingDirectory = Path.GetDirectoryName(serverScript);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.StandardOutputEncoding = Encoding.UTF8;
            psi.StandardErrorEncoding = Encoding.UTF8;

            psi.EnvironmentVariables["PORT"] = _port.ToString();
            psi.EnvironmentVariables["ARENA_DJ_DATA_DIR"] = _dataDir;
            psi.EnvironmentVariables["ARENA_DJ_MANAGED_RESTART"] = "1";
            psi.EnvironmentVariables["PYTHONUTF8"] = "1";
            psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8";
            psi.EnvironmentVariables["PYTHONUNBUFFERED"] = "1";
            psi.EnvironmentVariables["PYTHONNOUSERSITE"] = "1";
            psi.EnvironmentVariables["PYTHONDONTWRITEBYTECODE"] = "1";
            psi.EnvironmentVariables.Remove("PYTHONPATH");
            psi.EnvironmentVariables.Remove("PYTHONHOME");
            psi.EnvironmentVariables.Remove("VIRTUAL_ENV");

            string existingPath = Environment.GetEnvironmentVariable("PATH") ?? "";
            psi.EnvironmentVariables["PATH"] = bundledBinDir + ";" + existingPath;

            Process proc = new Process();
            proc.StartInfo = psi;
            proc.EnableRaisingEvents = true;
            proc.OutputDataReceived += delegate(object s, DataReceivedEventArgs e) { AppendLogLine(e.Data); };
            proc.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e) { AppendLogLine(e.Data); };
            proc.Exited += delegate
            {
                int exitCode = 0;
                try
                {
                    exitCode = proc.ExitCode;
                }
                catch
                {
                }

                _uiContext.Post(delegate
                {
                    bool wasStoppedByUser = _userRequestedStop;
                    if (_serverProcess == proc)
                    {
                        _serverProcess = null;
                    }
                    _isStarting = false;
                    UpdateTrayTooltip();

                    // Exit-Code 42 = geplanter Neustart nach 1-Klick-GitHub-Update
                    if (!wasStoppedByUser && exitCode == 42)
                    {
                        StartServer(false);
                        return;
                    }

                    if (!wasStoppedByUser && exitCode != 0)
                    {
                        DialogResult res = MessageBox.Show(
                            "Der Arena DJ Soundboard Server wurde unerwartet beendet (Exit-Code " + exitCode + ").\n\nM\u00F6chtest du das Server-Log anzeigen?",
                            "Arena DJ Soundboard",
                            MessageBoxButtons.YesNo,
                            MessageBoxIcon.Warning
                        );
                        if (res == DialogResult.Yes)
                        {
                            OpenLogFile();
                        }
                    }
                }, null);
            };

            _userRequestedStop = false;
            _isStarting = true;
            UpdateTrayTooltip();

            try
            {
                proc.Start();
                proc.BeginOutputReadLine();
                proc.BeginErrorReadLine();
                _serverProcess = proc;
            }
            catch (Exception ex)
            {
                _isStarting = false;
                UpdateTrayTooltip();
                MessageBox.Show(
                    "Server konnte nicht gestartet werden:\n" + ex.Message,
                    "Arena DJ Soundboard",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
                return;
            }

            ThreadPool.QueueUserWorkItem(delegate
            {
                bool ready = false;
                for (int i = 0; i < 120; i++)
                {
                    try
                    {
                        if (proc.HasExited) break;
                    }
                    catch
                    {
                        break;
                    }
                    if (IsPortListening(_port))
                    {
                        ready = true;
                        break;
                    }
                    Thread.Sleep(100);
                }

                _uiContext.Post(delegate
                {
                    _isStarting = false;
                    UpdateTrayTooltip();
                    if (ready && openBrowserWhenReady)
                    {
                        Program.OpenUrl(_localUrl);
                    }
                }, null);
            });
        }

        private void StopServerSync()
        {
            Process proc = _serverProcess;
            _serverProcess = null;
            _userRequestedStop = true;

            if (proc != null)
            {
                try
                {
                    if (!proc.HasExited)
                    {
                        // Zuerst sauberes Herunterfahren per lokalem API-Aufruf (stoppt ffplay/Audio sofort)
                        TryHttpShutdown();
                        if (!proc.WaitForExit(2500))
                        {
                            KillProcessTree(proc.Id);
                            proc.WaitForExit(1500);
                        }
                    }
                }
                catch
                {
                }
                try
                {
                    proc.Dispose();
                }
                catch
                {
                }
            }

            lock (_logLock)
            {
                CloseLogWriterLocked();
            }
        }

        private void TryHttpShutdown()
        {
            try
            {
                HttpWebRequest req = (HttpWebRequest)WebRequest.Create(_localUrl + "/api/system/shutdown");
                req.Method = "POST";
                req.Timeout = 1000;
                req.ReadWriteTimeout = 1000;
                req.ContentLength = 0;
                using (WebResponse resp = req.GetResponse())
                {
                }
            }
            catch
            {
            }
        }

        private static void KillProcessTree(int pid)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo("taskkill", "/PID " + pid + " /T /F");
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                using (Process p = Process.Start(psi))
                {
                    if (p != null) p.WaitForExit(2000);
                }
            }
            catch
            {
            }
        }

        private static bool IsPortListening(int port)
        {
            try
            {
                using (TcpClient client = new TcpClient())
                {
                    IAsyncResult res = client.BeginConnect("127.0.0.1", port, null, null);
                    bool connected = res.AsyncWaitHandle.WaitOne(200);
                    if (connected && client.Connected)
                    {
                        client.EndConnect(res);
                        return true;
                    }
                }
            }
            catch
            {
            }
            return false;
        }

        private static string GetLocalIPAddress()
        {
            try
            {
                using (Socket s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, 0))
                {
                    s.Connect("8.8.8.8", 80);
                    IPEndPoint ep = s.LocalEndPoint as IPEndPoint;
                    if (ep != null)
                    {
                        return ep.Address.ToString();
                    }
                }
            }
            catch
            {
            }

            try
            {
                foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up) continue;
                    if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    IPInterfaceProperties props = ni.GetIPProperties();
                    foreach (UnicastIPAddressInformation addr in props.UnicastAddresses)
                    {
                        if (addr.Address.AddressFamily == AddressFamily.InterNetwork)
                        {
                            string ip = addr.Address.ToString();
                            if (!ip.StartsWith("169.254."))
                            {
                                return ip;
                            }
                        }
                    }
                }
            }
            catch
            {
            }
            return null;
        }
    }
}
