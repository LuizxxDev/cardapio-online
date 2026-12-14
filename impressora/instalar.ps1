# Fabi Burguer - instalador da impressao do painel (Windows, inclusive ARM)
# Rode no PowerShell do computador da loja (o proprio instalador pede permissao de administrador):
#   [Net.ServicePointManager]::SecurityProtocol='Tls12'; iex ((New-Object Net.WebClient).DownloadString('https://fabi-burguer.vercel.app/impressora/instalar.ps1'))
# Texto sem acentos de proposito: assim funciona em qualquer configuracao de idioma do Windows.

$ErrorActionPreference = "Stop"
$SITE = "https://fabi-burguer.vercel.app"
$UM_COMANDO = "[Net.ServicePointManager]::SecurityProtocol='Tls12'; iex ((New-Object Net.WebClient).DownloadString('$SITE/impressora/instalar.ps1'))"
$teste = $env:FABI_TESTE   # so para testar o instalador: pasta onde tudo e criado, sem mexer em impressora nem energia
$pasta = if ($teste) { $teste } else { "C:\PainelFabi" }
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'

function Write-Passo($t) { Write-Host ""; Write-Host "== $t" -ForegroundColor Cyan }
function Write-Ok($t) { Write-Host "   OK: $t" -ForegroundColor Green }
function Write-Aviso($t) { Write-Host "   ATENCAO: $t" -ForegroundColor Yellow }

# 0. administrador
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin -and -not $teste) {
  Write-Host "Vou pedir permissao de administrador para instalar a impressora. Clique em SIM na janela do Windows." -ForegroundColor Yellow
  Start-Process powershell.exe -Verb RunAs -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-NoExit", "-Command", $UM_COMANDO)
  return
}

Write-Host "Fabi Burguer - instalacao da impressao do painel" -ForegroundColor Cyan
Write-Host "Computador: $env:COMPUTERNAME ($env:PROCESSOR_ARCHITECTURE)"
New-Item -ItemType Directory -Force $pasta | Out-Null

# 1. impressora com o driver Generic / Text Only (o mesmo que o iFood usa)
$DRV = "Generic / Text Only"
$TXT = 'Generic / Text Only|Text Only|Somente texto|Somente Texto'
$nomeImp = $null
function Get-DriverTextOnly {
  # 1) ja instalado (o nome pode variar com o idioma do Windows)
  $d = Get-PrinterDriver -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $TXT } | Select-Object -First 1
  if ($d) { return $d.Name }
  # 2) pelo nome, do repositorio do Windows
  try { Add-PrinterDriver -Name $DRV -ErrorAction Stop; return $DRV } catch { Write-Host "   driver nao esta no repositorio padrao, procurando nos arquivos do Windows..." }
  # 3) procura o .inf que traz o driver (ntprint.inf e parecidos) e instala a partir dele
  $infs = @(Get-ChildItem "$env:windir\INF\*.inf", "$env:windir\System32\DriverStore\FileRepository\*\*.inf" -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^(ntprint|prn)' } | Select-String -Pattern '"Generic / Text Only"' -SimpleMatch -List -ErrorAction SilentlyContinue | ForEach-Object { $_.Path })
  foreach ($inf in $infs) {
    try { Add-PrinterDriver -Name $DRV -InfPath $inf -ErrorAction Stop; Write-Host "   instalado de $inf"; return $DRV } catch { }
    try { pnputil /add-driver "$inf" | Out-Null; Add-PrinterDriver -Name $DRV -ErrorAction Stop; Write-Host "   instalado de $inf (pnputil)"; return $DRV } catch { }
  }
  return $null
}
if ($teste) { Write-Passo "Impressora (pulado no teste)" } else {
  Write-Passo "Impressora Generic / Text Only"
  Write-Host "   impressoras deste computador:"
  Get-Printer | ForEach-Object { Write-Host ("     - " + $_.Name + "  |  driver: " + $_.DriverName + "  |  porta: " + $_.PortName) }
  $portas = @(Get-PrinterPort | Where-Object { $_.Name -like "USB*" } | Sort-Object Name)
  Write-Host ("   portas USB de impressora: " + $(if ($portas.Count) { ($portas | ForEach-Object { $_.Name + " (" + $_.Description + ")" }) -join ", " } else { "nenhuma" }))

  # a impressora que o iFood ja usa (GoldenSky) ou qualquer Text Only que ja exista
  $imp = if ($env:FABI_NOVA) { $null } else { Get-Printer | Where-Object { $_.Name -match 'golden|ifood|pos.?80' -or $_.DriverName -match 'golden|pos.?80' } | Sort-Object @{ e = { $_.PortName -notlike "USB*" } } | Select-Object -First 1 }
  if (-not $imp -and -not $env:FABI_NOVA) { $imp = Get-Printer | Where-Object { $_.DriverName -match $TXT } | Sort-Object @{ e = { $_.PortName -notlike "USB*" } } | Select-Object -First 1 }
  if ($imp) {
    Write-Ok "usando a impressora que ja existia (a mesma do iFood): '$($imp.Name)' | driver '$($imp.DriverName)' | porta $($imp.PortName)"
    $v = (Get-PrinterDriver -Name $imp.DriverName -ErrorAction SilentlyContinue | Select-Object -First 1).MajorVersion
    if ($v -eq 4) { Write-Aviso "o driver desta impressora e da versao 4; se o papel de teste nao sair, rode de novo com: `$env:FABI_NOVA='1' antes do comando" }
  }
  else {
    if (-not $portas.Count) { throw "Nao encontrei a porta USB da impressora. Ligue a Goldensky no USB, espere 10 segundos e rode o comando de novo." }
    if ($portas.Count -gt 1) { Write-Aviso ("ha mais de uma porta USB de impressora; usando " + $portas[-1].Name) }
    $drv = Get-DriverTextOnly
    $raw = $false
    if (-not $drv) {
      # sem o Text Only: qualquer driver serve, porque o programa manda o comprovante em modo RAW, que passa direto para a porta USB
      # drivers da versao 3 entregam o RAW sem mexer (testado); os da versao 4 podem descartar, ficam por ultimo
      $todos = @(Get-PrinterDriver -ErrorAction SilentlyContinue)
      $drv = @("Microsoft enhanced Point and Print compatibility driver", "Microsoft Shared Fax Driver") | Where-Object { $n = $_; $todos | Where-Object { $_.Name -eq $n } } | Select-Object -First 1
      if (-not $drv) { $drv = $todos | Where-Object { $_.MajorVersion -eq 3 } | Select-Object -First 1 -ExpandProperty Name }
      if (-not $drv) { $drv = $todos | Select-Object -First 1 -ExpandProperty Name }
      if (-not $drv) { throw "Nao achei nenhum driver de impressora para usar. Mande uma foto desta tela." }
      $raw = $true; Write-Aviso "o Windows deste computador nao tem o driver Text Only; usando '$drv' so como passagem (modo RAW)"
    }
    $nome = "POS80"; $i = 2; while (Get-Printer -Name $nome -ErrorAction SilentlyContinue) { $nome = "POS80 ($i)"; $i++ }
    Add-Printer -Name $nome -DriverName $drv -PortName $portas[-1].Name
    $imp = Get-Printer -Name $nome
    Write-Ok "criada: '$($imp.Name)' com o driver '$drv' na porta $($imp.PortName)"
  }
  $nomeImp = $imp.Name

  # 2. teste direto na impressora, sem navegador
  Write-Passo "Imprimindo um teste direto na impressora"
  Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class FabiRawTeste {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public class DOCINFO { public string pDocName; public string pOutputFile; public string pDataType; }
  [DllImport("winspool.drv", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool OpenPrinter(string n, out IntPtr h, IntPtr d);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool ClosePrinter(IntPtr h);
  [DllImport("winspool.drv", SetLastError = true, CharSet = CharSet.Unicode)] static extern int StartDocPrinter(IntPtr h, int l, [In] DOCINFO di);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool EndDocPrinter(IntPtr h);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool StartPagePrinter(IntPtr h);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool EndPagePrinter(IntPtr h);
  [DllImport("winspool.drv", SetLastError = true)] static extern bool WritePrinter(IntPtr h, byte[] b, int n, out int w);
  public static void Enviar(string imp, byte[] d) {
    IntPtr h; if (!OpenPrinter(imp, out h, IntPtr.Zero)) throw new Exception("nao abriu a impressora (erro " + Marshal.GetLastWin32Error() + ")");
    try { DOCINFO di = new DOCINFO(); di.pDocName = "Fabi Burguer - teste"; di.pDataType = "RAW";
      if (StartDocPrinter(h, 1, di) == 0) throw new Exception("impressora recusou (erro " + Marshal.GetLastWin32Error() + ")");
      try { StartPagePrinter(h); int w; if (!WritePrinter(h, d, d.Length, out w)) throw new Exception("falhou ao enviar (erro " + Marshal.GetLastWin32Error() + ")"); EndPagePrinter(h); } finally { EndDocPrinter(h); }
    } finally { ClosePrinter(h); }
  }
}
"@
  $txt = "FABI BURGUER`n" + "TESTE DA IMPRESSORA - $(Get-Date -Format 'dd/MM HH:mm')`n" + "Se voce consegue ler isto, a impressora`nesta funcionando pelo modo Text Only.`n`n`n`n"
  $bytes = [byte[]](0x1b, 0x40) + [Text.Encoding]::ASCII.GetBytes($txt) + [byte[]](0x1d, 0x56, 0x42, 0)
  try { [FabiRawTeste]::Enviar($nomeImp, $bytes); Write-Ok "teste enviado para '$nomeImp'. Confira se saiu um papel LEGIVEL." }
  catch { Write-Aviso ("o teste falhou: " + $_.Exception.Message) }
}

# 3. programa de impressao
Write-Passo "Programa de impressao"
$prog = Join-Path $pasta "fabi-impressora.ps1"
(New-Object Net.WebClient).DownloadFile("$SITE/impressora/fabi-impressora.ps1", $prog)
Unblock-File $prog -ErrorAction SilentlyContinue
Write-Ok "baixado em $prog"

# 4. atalhos (area de trabalho e inicializacao do Windows)
Write-Passo "Atalhos"
$shell = New-Object -ComObject WScript.Shell
$desk = if ($teste) { $pasta } else { [Environment]::GetFolderPath("Desktop") }
$ini = if ($teste) { $pasta } else { [Environment]::GetFolderPath("Startup") }
# navegador do painel: Google Chrome (o da loja); se nao tiver, Edge
$nav = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $nav) { $nav = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe" -ErrorAction SilentlyContinue).'(default)' }
if (-not $nav -or -not (Test-Path $nav)) { $nav = @("${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1; if ($nav) { Write-Aviso "nao achei o Google Chrome; o atalho do painel usa o Edge" } }
# perfil separado: as opcoes de som automatico so valem numa janela propria do navegador
$argPainel = "--user-data-dir=`"$pasta\Navegador`" --autoplay-policy=no-user-gesture-required --app=$SITE/painel"
if (-not $nav) { $nav = "$env:windir\explorer.exe"; $argPainel = "$SITE/painel"; Write-Aviso "nao achei o Chrome nem o Edge; o atalho do painel abre o navegador padrao" }
else { Write-Host "   painel vai abrir em: $nav" }
$argProg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File `"$prog`""
if ($nomeImp) { $argProg += " -Impressora `"$nomeImp`"" }
foreach ($dir in @($desk, $ini) | Select-Object -Unique) {
  $a = $shell.CreateShortcut((Join-Path $dir "Fabi Burguer - impressao.lnk")); $a.TargetPath = "powershell.exe"; $a.Arguments = $argProg; $a.WorkingDirectory = $pasta; $a.WindowStyle = 7; $a.Save()
  $a = $shell.CreateShortcut((Join-Path $dir "Painel Fabi Burguer.lnk")); $a.TargetPath = $nav; $a.Arguments = $argPainel; $a.WorkingDirectory = $pasta; $a.Save()
}
Write-Ok "atalhos criados na area de trabalho e para abrir junto com o Windows"

# 5. energia: nao suspender com o computador na tomada
if (-not $teste) {
  Write-Passo "Energia"
  powercfg /change standby-timeout-ac 0 | Out-Null; powercfg /change hibernate-timeout-ac 0 | Out-Null
  Write-Ok "o computador nao suspende mais na tomada"
}

# 6. abre o programa e confere
Write-Passo "Abrindo o programa de impressao"
if ($teste) { Write-Ok "pulado no teste" } else {
  Start-Process explorer.exe (Join-Path $desk "Fabi Burguer - impressao.lnk")
  $st = $null
  for ($i = 0; $i -lt 15 -and -not $st; $i++) { Start-Sleep -Seconds 1; try { $st = Invoke-RestMethod "http://127.0.0.1:17777/status" -TimeoutSec 2 } catch { } }
  if ($st -and $st.ok) { Write-Ok "programa respondendo, impressora: $($st.impressora)" }
  elseif ($st) { Write-Aviso ("o programa abriu, mas: " + $st.erro) }
  else { Write-Aviso "o programa nao respondeu. Abra o atalho 'Fabi Burguer - impressao' e veja a mensagem na janela azul." }
  Start-Process explorer.exe (Join-Path $desk "Painel Fabi Burguer.lnk")
}

Write-Host ""
Write-Host "PRONTO. Agora, no painel que abriu:" -ForegroundColor Cyan
Write-Host " 1. Entre com o login da loja."
Write-Host " 2. Em Impressora, escolha 'Programa de impressao (Text Only)'."
Write-Host " 3. Se o Chrome perguntar sobre acessar apps e servicos neste dispositivo, clique em PERMITIR."
Write-Host " 4. Em Formato, deixe 'Imagem' e clique em 'Imprimir teste'. Se sair simbolos, escolha 'So texto'."
