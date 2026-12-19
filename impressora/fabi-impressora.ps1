# Fabi Burguer - programa de impressão do painel
#
# O navegador não consegue mandar o comprovante direto para uma impressora "Generic / Text Only":
# ele converte a página e a impressora recebe símbolos. Este programa fica aberto no computador
# da loja, recebe o comprovante já pronto do painel (https://fabi-burguer.vercel.app/painel)
# e o entrega à impressora sem conversão (modo RAW), como fazem os programas de pedidos.
#
# Só aceita conexões do próprio computador e só imprime o que vier do painel da Fabi Burguer.
#
# Também abaixa os outros sons do computador (música, iFood...) enquanto o painel avisa um pedido novo,
# e devolve cada um ao volume de antes quando o aviso termina.
#
# Uso: powershell -NoProfile -ExecutionPolicy Bypass -File fabi-impressora.ps1 [-Impressora "Nome"] [-Porta 17777]
#      [-NivelOutros 15] (volume dos outros sons durante o aviso, em % do volume deles)
#      [-VolumeMinimo 60] (volume geral mínimo durante o aviso, em %; 0 = não mexe no volume geral)

param(
  [string]$Impressora = "",
  [int]$Porta = 17777,
  [string]$Arquivo = "",  # só para teste: grava os bytes neste arquivo em vez de imprimir
  [ValidateRange(0, 100)][int]$NivelOutros = 15,
  [ValidateRange(0, 100)][int]$VolumeMinimo = 60
)

$ErrorActionPreference = "Stop"
$VERSAO = 3
$ORIGENS = @("https://fabi-burguer.vercel.app", "http://localhost:5500")
$LIMITE = 4MB
$host.UI.RawUI.WindowTitle = "Fabi Burguer - impressão (deixe aberto)"

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class FabiRaw {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public class DOCINFO { public string pDocName; public string pOutputFile; public string pDataType; }
  [DllImport("winspool.drv", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool OpenPrinter(string nome, out IntPtr h, IntPtr padrao);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool ClosePrinter(IntPtr h);
  [DllImport("winspool.drv", SetLastError = true, CharSet = CharSet.Unicode)] static extern int StartDocPrinter(IntPtr h, int nivel, [In] DOCINFO di);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool EndDocPrinter(IntPtr h);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool StartPagePrinter(IntPtr h);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool EndPagePrinter(IntPtr h);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool WritePrinter(IntPtr h, byte[] dados, int n, out int escritos);
  [StructLayout(LayoutKind.Sequential)]
  struct JOB_INFO_1 { public uint JobId; public IntPtr pPrinterName, pMachineName, pUserName, pDocument, pDatatype, pStatus; public uint Status; }
  [DllImport("winspool.drv", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool GetJobW(IntPtr h, uint id, uint nivel, IntPtr dados, uint tam, out uint precisa);
  [DllImport("winspool.drv", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool SetJobW(IntPtr h, uint id, uint nivel, IntPtr dados, uint comando);
  // true = o comprovante já saiu da fila do Windows para a impressora; false = ainda está lá (sem papel, tampa aberta, desligada...)
  public static bool Saiu(string impressora, int id, bool cancelar) {
    IntPtr h;
    if (!OpenPrinter(impressora, out h, IntPtr.Zero)) throw new Exception("nao abriu a impressora (erro " + Marshal.GetLastWin32Error() + ")");
    try {
      uint n; GetJobW(h, (uint)id, 1, IntPtr.Zero, 0, out n);
      int erro = Marshal.GetLastWin32Error();
      if (erro == 87) return true;                                // não está mais na fila
      if (erro != 122) throw new Exception("nao leu a fila (erro " + erro + ")");
      IntPtr b = Marshal.AllocHGlobal((int)n);
      try {
        if (!GetJobW(h, (uint)id, 1, b, n, out n)) { if (Marshal.GetLastWin32Error() == 87) return true; }
        else { JOB_INFO_1 j = (JOB_INFO_1)Marshal.PtrToStructure(b, typeof(JOB_INFO_1)); if ((j.Status & 0x1080) != 0) return true; } // impresso ou concluído
      } finally { Marshal.FreeHGlobal(b); }
      if (cancelar) SetJobW(h, (uint)id, 0, IntPtr.Zero, 5);      // tira da fila: o painel manda de novo, sem sair repetido
      return false;
    } finally { ClosePrinter(h); }
  }
  public static int Enviar(string impressora, byte[] dados, string nome, string saida) {
    IntPtr h;
    if (!OpenPrinter(impressora, out h, IntPtr.Zero)) throw new Exception("nao abriu a impressora '" + impressora + "' (erro " + Marshal.GetLastWin32Error() + ")");
    try {
      DOCINFO di = new DOCINFO(); di.pDocName = nome; di.pDataType = "RAW"; di.pOutputFile = saida;
      int id = StartDocPrinter(h, 1, di);
      if (id == 0) throw new Exception("a impressora recusou o trabalho (erro " + Marshal.GetLastWin32Error() + ")");
      try {
        StartPagePrinter(h);
        int escritos;
        if (!WritePrinter(h, dados, dados.Length, out escritos) || escritos != dados.Length) throw new Exception("nao enviou tudo (erro " + Marshal.GetLastWin32Error() + ")");
        EndPagePrinter(h);
      } finally { EndDocPrinter(h); }
      return id;
    } finally { ClosePrinter(h); }
  }
}
"@

# controle de volume do Windows (Core Audio): abaixa os outros programas durante o aviso do painel
$SOM = $false
try {
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace FabiAudio {
  [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] public class MMDeviceEnumerator { }
  [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IMMDeviceEnumerator { void EnumAudioEndpoints(int f, int m, out IntPtr d); void GetDefaultAudioEndpoint(int f, int r, out IMMDevice d); }
  [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IMMDevice { void Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o); }
  [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IAudioSessionManager2 { void GetAudioSessionControl(IntPtr g, int f, out IntPtr c); void GetSimpleAudioVolume(IntPtr g, int f, out IntPtr v); void GetSessionEnumerator(out IAudioSessionEnumerator e); }
  [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IAudioSessionEnumerator { void GetCount(out int n); void GetSession(int i, out IAudioSessionControl2 s); }
  [ComImport, Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IAudioSessionControl2 {
    void GetState(out int s);
    void GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] out string n);
    void SetDisplayName([MarshalAs(UnmanagedType.LPWStr)] string n, ref Guid g);
    void GetIconPath([MarshalAs(UnmanagedType.LPWStr)] out string p);
    void SetIconPath([MarshalAs(UnmanagedType.LPWStr)] string p, ref Guid g);
    void GetGroupingParam(out Guid g);
    void SetGroupingParam(ref Guid g, ref Guid c);
    void RegisterAudioSessionNotification(IntPtr n);
    void UnregisterAudioSessionNotification(IntPtr n);
    void GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string s);
    void GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string s);
    void GetProcessId(out uint pid);
    [PreserveSig] int IsSystemSoundsSession();
    void SetDuckingPreference([MarshalAs(UnmanagedType.Bool)] bool o);
  }
  [ComImport, Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface ISimpleAudioVolume {
    void SetMasterVolume(float v, ref Guid g); void GetMasterVolume(out float v);
    void SetMute([MarshalAs(UnmanagedType.Bool)] bool m, ref Guid g); void GetMute([MarshalAs(UnmanagedType.Bool)] out bool m);
  }
  [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IAudioEndpointVolume {
    void RegisterControlChangeNotify(IntPtr n); void UnregisterControlChangeNotify(IntPtr n); void GetChannelCount(out uint n);
    void SetMasterVolumeLevel(float db, ref Guid g); void SetMasterVolumeLevelScalar(float v, ref Guid g);
    void GetMasterVolumeLevel(out float db); void GetMasterVolumeLevelScalar(out float v);
    void SetChannelVolumeLevel(uint c, float db, ref Guid g); void SetChannelVolumeLevelScalar(uint c, float v, ref Guid g);
    void GetChannelVolumeLevel(uint c, out float db); void GetChannelVolumeLevelScalar(uint c, out float v);
    void SetMute([MarshalAs(UnmanagedType.Bool)] bool m, ref Guid g); void GetMute([MarshalAs(UnmanagedType.Bool)] out bool m);
  }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct PROCESSENTRY32W {
    public uint dwSize, cntUsage, th32ProcessID; public IntPtr th32DefaultHeapID; public uint th32ModuleID, cntThreads, th32ParentProcessID;
    public int pcPriClassBase; public uint dwFlags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
  }
  public static class Som {
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint f, uint p);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32FirstW(IntPtr h, ref PROCESSENTRY32W e);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32NextW(IntPtr h, ref PROCESSENTRY32W e);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("iphlpapi.dll")] static extern uint GetExtendedTcpTable(IntPtr t, ref int n, bool ordem, int af, int classe, uint r);

    class Mudanca { public ISimpleAudioVolume vol; public float antes, pus; public string nome; }
    static Dictionary<string, Mudanca> mud = new Dictionary<string, Mudanca>();
    static IAudioEndpointVolume geral; static bool geralMudou, geralMudo; static float geralAntes, geralPus;
    static Guid NADA = Guid.Empty;

    // processo (o navegador do painel) que abriu esta conexão com o programa
    public static uint DonoDaConexao(int portaCliente, int portaServidor) {
      int n = 0; GetExtendedTcpTable(IntPtr.Zero, ref n, false, 2, 5, 0);
      for (int tent = 0; tent < 3; tent++) {
        n += 4096; IntPtr b = Marshal.AllocHGlobal(n);
        try {
          if (GetExtendedTcpTable(b, ref n, false, 2, 5, 0) != 0) continue;
          int linhas = Marshal.ReadInt32(b);
          for (int i = 0; i < linhas; i++) {
            IntPtr l = new IntPtr(b.ToInt64() + 4 + i * 24);
            int pl = Porta(Marshal.ReadInt32(l, 8)), pr = Porta(Marshal.ReadInt32(l, 16));
            if (pl == portaCliente && pr == portaServidor) return (uint)Marshal.ReadInt32(l, 20);
          }
          return 0;
        } finally { Marshal.FreeHGlobal(b); }
      }
      return 0;
    }
    static int Porta(int v) { return ((v & 0xFF) << 8) | ((v >> 8) & 0xFF); }

    static void Processos(Dictionary<uint, uint> pai, Dictionary<uint, string> nome) {
      IntPtr h = CreateToolhelp32Snapshot(2, 0); if (h == IntPtr.Zero || h == new IntPtr(-1)) return;
      try {
        PROCESSENTRY32W e = new PROCESSENTRY32W(); e.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
        if (!Process32FirstW(h, ref e)) return;
        do { pai[e.th32ProcessID] = e.th32ParentProcessID; nome[e.th32ProcessID] = e.szExeFile; } while (Process32NextW(h, ref e));
      } finally { CloseHandle(h); }
    }
    // sobe pelos processos de mesmo nome (chrome.exe -> chrome.exe ...) até a janela principal do navegador
    static uint Raiz(uint pid, Dictionary<uint, uint> pai, Dictionary<uint, string> nome) {
      string n; if (!nome.TryGetValue(pid, out n)) return pid;
      for (int i = 0; i < 12; i++) {
        uint p; string pn;
        if (!pai.TryGetValue(pid, out p) || p == 0 || p == pid || !nome.TryGetValue(p, out pn) || !string.Equals(pn, n, StringComparison.OrdinalIgnoreCase)) break;
        pid = p;
      }
      return pid;
    }

    public static string Abaixar(uint pedinte, float nivel, float minimo) {
      Dictionary<uint, uint> pai = new Dictionary<uint, uint>(); Dictionary<uint, string> nome = new Dictionary<uint, string>();
      Processos(pai, nome);
      uint raizPainel = pedinte == 0 ? 0 : Raiz(pedinte, pai, nome);
      IMMDeviceEnumerator en = (IMMDeviceEnumerator)new MMDeviceEnumerator();
      IMMDevice dev; en.GetDefaultAudioEndpoint(0, 0, out dev);
      object o; Guid iid = typeof(IAudioSessionManager2).GUID; dev.Activate(ref iid, 23, IntPtr.Zero, out o);
      IAudioSessionEnumerator lista; ((IAudioSessionManager2)o).GetSessionEnumerator(out lista);
      int qtd; lista.GetCount(out qtd);
      List<string> baixou = new List<string>();
      for (int i = 0; i < qtd; i++) {
        try {
          IAudioSessionControl2 s; lista.GetSession(i, out s);
          int st; s.GetState(out st); if (st == 2) continue;          // sessão encerrada
          if (s.IsSystemSoundsSession() == 0) continue;               // sons do Windows: deixa
          string id; s.GetSessionInstanceIdentifier(out id); if (id == null || mud.ContainsKey(id)) continue;
          uint pid; s.GetProcessId(out pid);
          string pn; if (!nome.TryGetValue(pid, out pn)) pn = "?";
          bool doPainel = pedinte != 0 ? (pid != 0 && Raiz(pid, pai, nome) == raizPainel)
                                       : Array.IndexOf(new string[] { "chrome.exe", "msedge.exe", "firefox.exe" }, pn.ToLowerInvariant()) >= 0;
          ISimpleAudioVolume v = (ISimpleAudioVolume)s; float atual; v.GetMasterVolume(out atual);
          float alvo = doPainel ? 1f : atual * nivel;
          if (Math.Abs(alvo - atual) < 0.01f) continue;
          v.SetMasterVolume(alvo, ref NADA);
          Mudanca m = new Mudanca(); m.vol = v; m.antes = atual; m.pus = alvo; m.nome = pn; mud[id] = m;
          if (!doPainel) baixou.Add(pn);
        } catch { }
      }
      if (minimo > 0 && !geralMudou) {
        try {
          iid = typeof(IAudioEndpointVolume).GUID; dev.Activate(ref iid, 23, IntPtr.Zero, out o);
          IAudioEndpointVolume g = (IAudioEndpointVolume)o; float atual; bool mudo;
          g.GetMasterVolumeLevelScalar(out atual); g.GetMute(out mudo);
          if (mudo || atual < minimo) {
            geral = g; geralAntes = atual; geralMudo = mudo; geralPus = Math.Max(atual, minimo); geralMudou = true;
            g.SetMasterVolumeLevelScalar(geralPus, ref NADA); if (mudo) g.SetMute(false, ref NADA);
          }
        } catch { }
      }
      return baixou.Count == 0 ? "" : string.Join(", ", baixou.ToArray());
    }

    // devolve o volume de antes, a não ser que alguém tenha mexido nele durante o aviso
    public static int Voltar() {
      int n = 0;
      foreach (Mudanca m in mud.Values) {
        try { float a; m.vol.GetMasterVolume(out a); if (Math.Abs(a - m.pus) < 0.02f) { m.vol.SetMasterVolume(m.antes, ref NADA); n++; } } catch { }
      }
      mud.Clear();
      if (geralMudou) {
        try { float a; geral.GetMasterVolumeLevelScalar(out a); if (Math.Abs(a - geralPus) < 0.02f) { geral.SetMasterVolumeLevelScalar(geralAntes, ref NADA); if (geralMudo) geral.SetMute(true, ref NADA); } } catch { }
        geralMudou = false; geral = null;
      }
      return n;
    }

    // só para conferência: nome e volume de cada som tocando agora
    public static string Listar() {
      Dictionary<uint, uint> pai = new Dictionary<uint, uint>(); Dictionary<uint, string> nome = new Dictionary<uint, string>();
      Processos(pai, nome);
      IMMDeviceEnumerator en = (IMMDeviceEnumerator)new MMDeviceEnumerator();
      IMMDevice dev; en.GetDefaultAudioEndpoint(0, 0, out dev);
      object o; Guid iid = typeof(IAudioSessionManager2).GUID; dev.Activate(ref iid, 23, IntPtr.Zero, out o);
      IAudioSessionEnumerator lista; ((IAudioSessionManager2)o).GetSessionEnumerator(out lista);
      int qtd; lista.GetCount(out qtd); List<string> r = new List<string>();
      for (int i = 0; i < qtd; i++) {
        IAudioSessionControl2 s; lista.GetSession(i, out s); int st; s.GetState(out st); if (st == 2) continue;
        uint pid; s.GetProcessId(out pid); string pn; if (!nome.TryGetValue(pid, out pn)) pn = "?";
        float v; ((ISimpleAudioVolume)s).GetMasterVolume(out v);
        r.Add(pn + "#" + pid + "=" + Math.Round(v * 100));
      }
      iid = typeof(IAudioEndpointVolume).GUID; dev.Activate(ref iid, 23, IntPtr.Zero, out o);
      float g; ((IAudioEndpointVolume)o).GetMasterVolumeLevelScalar(out g); r.Add("geral=" + Math.Round(g * 100));
      return string.Join(" ", r.ToArray());
    }
  }
}
"@
$SOM = $true
} catch { Write-Host ("Aviso: o controle de volume não carregou ({0}). A impressão funciona normalmente." -f $_.Exception.Message) -ForegroundColor Yellow }
$script:voltarEm = $null

function Get-ImpressoraAlvo {
  if ($Impressora) { return $Impressora }
  $p = Get-CimInstance Win32_Printer | Where-Object { $_.DriverName -match 'Generic / Text Only|Text Only|Somente texto' } | Select-Object -First 1
  if ($p) { return $p.Name }
  return $null
}

function Send-Resposta($fluxo, [int]$codigo, [string]$texto, $dados, [string]$origem) {
  $corpo = [Text.Encoding]::UTF8.GetBytes(($dados | ConvertTo-Json -Compress))
  $cab = "HTTP/1.1 $codigo $texto`r`nContent-Type: application/json; charset=utf-8`r`nContent-Length: $($corpo.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n"
  if ($origem) {
    $cab += "Access-Control-Allow-Origin: $origem`r`nVary: Origin`r`nAccess-Control-Allow-Methods: GET, POST, OPTIONS`r`nAccess-Control-Allow-Headers: content-type`r`nAccess-Control-Allow-Private-Network: true`r`nAccess-Control-Max-Age: 600`r`n"
  }
  $b = [Text.Encoding]::ASCII.GetBytes($cab + "`r`n")
  $fluxo.Write($b, 0, $b.Length); $fluxo.Write($corpo, 0, $corpo.Length); $fluxo.Flush()
}

function Invoke-Atender($cliente) {
  $cliente.ReceiveTimeout = 5000; $cliente.SendTimeout = 5000
  $fluxo = $cliente.GetStream()
  $latin = [Text.Encoding]::GetEncoding(28591)
  $buf = New-Object byte[] 65536
  $ms = New-Object System.IO.MemoryStream
  $fim = -1
  while ($fim -lt 0) {
    $n = $fluxo.Read($buf, 0, $buf.Length)
    if ($n -le 0) { return }
    $ms.Write($buf, 0, $n)
    $fim = $latin.GetString($ms.ToArray()).IndexOf("`r`n`r`n")
    if ($fim -lt 0 -and $ms.Length -gt 65536) { return }
  }
  $tudo = $ms.ToArray()
  $linhas = $latin.GetString($tudo, 0, $fim) -split "`r`n"
  $partes = $linhas[0] -split ' '
  $metodo = $partes[0]; $caminho = ($partes[1] -split '\?')[0]
  $cab = @{}
  foreach ($l in $linhas[1..($linhas.Length - 1)]) { $i = $l.IndexOf(':'); if ($i -gt 0) { $cab[$l.Substring(0, $i).Trim().ToLower()] = $l.Substring($i + 1).Trim() } }

  $origem = $cab['origin']
  if ($origem -and ($ORIGENS -notcontains $origem)) { Send-Resposta $fluxo 403 "Forbidden" @{ ok = $false; erro = "origem nao permitida" } ""; return }

  if ($metodo -eq "OPTIONS") { Send-Resposta $fluxo 204 "No Content" @{} $origem; return }

  # aviso do painel: abaixa os outros sons (/abaixar) e devolve quando a voz termina (/voltar)
  if ($metodo -eq "POST" -and ($caminho -eq "/abaixar" -or $caminho -eq "/voltar")) {
    if (-not $SOM) { Send-Resposta $fluxo 200 "OK" @{ ok = $false; erro = "controle de volume indisponível" } $origem; return }
    if ($caminho -eq "/voltar") { $script:voltarEm = (Get-Date).AddMilliseconds(400); Send-Resposta $fluxo 200 "OK" @{ ok = $true } $origem; return }
    try {
      $dono = 0; try { $dono = [FabiAudio.Som]::DonoDaConexao($cliente.Client.RemoteEndPoint.Port, $Porta) } catch { }
      $quem = [FabiAudio.Som]::Abaixar($dono, $NivelOutros / 100, $VolumeMinimo / 100)
      $script:voltarEm = (Get-Date).AddSeconds(30)   # segurança: volta sozinho mesmo se o painel não avisar
      if ($quem) { Write-Host ("{0:HH:mm:ss}  pedido chegando: abaixei {1}" -f (Get-Date), $quem) }
      Send-Resposta $fluxo 200 "OK" @{ ok = $true } $origem
    } catch { Send-Resposta $fluxo 200 "OK" @{ ok = $false; erro = $_.Exception.Message } $origem }
    return
  }

  $alvo = Get-ImpressoraAlvo
  if ($metodo -eq "GET" -and $caminho -eq "/status") {
    if ($Arquivo) { Send-Resposta $fluxo 200 "OK" @{ ok = $true; impressora = "arquivo de teste"; versao = $VERSAO; som = $SOM } $origem; return }
    if ($alvo) { Send-Resposta $fluxo 200 "OK" @{ ok = $true; impressora = $alvo; versao = $VERSAO; som = $SOM } $origem }
    else { Send-Resposta $fluxo 200 "OK" @{ ok = $false; versao = $VERSAO; erro = "Nenhuma impressora com o driver Generic / Text Only foi encontrada no Windows." } $origem }
    return
  }

  # o comprovante já saiu da fila? POST com cancelar=1 desiste dele (a impressora parou) e o painel tenta de novo depois
  if ($caminho -eq "/trabalho" -and ($metodo -eq "GET" -or $metodo -eq "POST")) {
    $id = 0; if ($partes[1] -match '[?&]id=(\d{1,9})(&|$)') { $id = [int]$Matches[1] }
    if ($id -le 0 -or -not $alvo) { Send-Resposta $fluxo 400 "Bad Request" @{ ok = $false; erro = "trabalho inválido" } $origem; return }
    try {
      $cancelar = $metodo -eq "POST" -and $partes[1] -match '[?&]cancelar=1(&|$)'
      $saiu = [FabiRaw]::Saiu($alvo, $id, $cancelar)
      if ($cancelar -and -not $saiu) { Write-Host ("{0:HH:mm:ss}  ATENÇÃO: a impressora parou. Confira papel, tampa, cabo e energia." -f (Get-Date)) -ForegroundColor Red }
      Send-Resposta $fluxo 200 "OK" @{ ok = $true; pronto = $saiu } $origem
    } catch { Send-Resposta $fluxo 500 "Internal Server Error" @{ ok = $false; erro = $_.Exception.Message } $origem }
    return
  }

  if ($metodo -eq "POST" -and $caminho -eq "/imprimir") {
    $tam = 0; [void][int]::TryParse($cab['content-length'], [ref]$tam)
    if ($tam -le 0 -or $tam -gt $LIMITE) { Send-Resposta $fluxo 413 "Payload Too Large" @{ ok = $false; erro = "comprovante vazio ou grande demais" } $origem; return }
    $corpo = New-Object System.IO.MemoryStream
    $ja = $tudo.Length - ($fim + 4)
    if ($ja -gt 0) { $corpo.Write($tudo, $fim + 4, [Math]::Min($ja, $tam)) }
    while ($corpo.Length -lt $tam) {
      $n = $fluxo.Read($buf, 0, [Math]::Min($buf.Length, $tam - $corpo.Length))
      if ($n -le 0) { break }
      $corpo.Write($buf, 0, $n)
    }
    if ($corpo.Length -ne $tam) { Send-Resposta $fluxo 400 "Bad Request" @{ ok = $false; erro = "comprovante incompleto" } $origem; return }
    $dados = $corpo.ToArray()
    $trabalho = 0
    try {
      if ($Arquivo) { $f = [IO.File]::Open($Arquivo, 'Append'); $f.Write($dados, 0, $dados.Length); $f.Close(); $alvo = "arquivo de teste" }
      elseif (-not $alvo) { throw "nenhuma impressora com o driver Generic / Text Only foi encontrada no Windows" }
      else { $trabalho = [FabiRaw]::Enviar($alvo, $dados, "Fabi Burguer - pedido", $null) }
      Write-Host ("{0:HH:mm:ss}  enviado para {1} ({2} bytes)" -f (Get-Date), $alvo, $dados.Length) -ForegroundColor Green
      Send-Resposta $fluxo 200 "OK" @{ ok = $true; impressora = $alvo; trabalho = $trabalho } $origem
    } catch {
      Write-Host ("{0:HH:mm:ss}  ERRO: {1}" -f (Get-Date), $_.Exception.Message) -ForegroundColor Red
      Send-Resposta $fluxo 500 "Internal Server Error" @{ ok = $false; erro = $_.Exception.Message } $origem
    }
    return
  }
  Send-Resposta $fluxo 404 "Not Found" @{ ok = $false; erro = "rota desconhecida" } $origem
}

$ouvinte = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Porta)
try { $ouvinte.Start() } catch {
  Write-Host "A porta $Porta já está em uso: o programa de impressão provavelmente já está aberto." -ForegroundColor Yellow
  Start-Sleep -Seconds 8; exit 1
}
$alvo = Get-ImpressoraAlvo
Write-Host "Fabi Burguer - programa de impressão (versão $VERSAO)" -ForegroundColor Cyan
if ($Arquivo) { Write-Host "MODO TESTE: grava em $Arquivo" -ForegroundColor Yellow }
elseif ($alvo) { Write-Host "Impressora: $alvo" }
else { Write-Host "Nenhuma impressora 'Generic / Text Only' encontrada. Instale a impressora com esse driver (veja o guia)." -ForegroundColor Yellow }
if ($SOM) { Write-Host "Aviso de pedido: abaixa os outros sons para $NivelOutros% enquanto o painel fala." }
Write-Host "Deixe esta janela aberta (pode minimizar). Para parar, feche a janela."
while ($true) {
  while (-not $ouvinte.Pending()) {
    Start-Sleep -Milliseconds 100
    if ($script:voltarEm -and (Get-Date) -ge $script:voltarEm) { $script:voltarEm = $null; try { [void][FabiAudio.Som]::Voltar() } catch { } }
  }
  $cliente = $ouvinte.AcceptTcpClient()
  try { Invoke-Atender $cliente } catch { Write-Host ("{0:HH:mm:ss}  erro na conexão: {1}" -f (Get-Date), $_.Exception.Message) -ForegroundColor Red } finally { $cliente.Close() }
}
