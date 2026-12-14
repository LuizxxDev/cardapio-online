# Fabi Burguer - programa de impressão do painel
#
# O navegador não consegue mandar o comprovante direto para uma impressora "Generic / Text Only":
# ele converte a página e a impressora recebe símbolos. Este programa fica aberto no computador
# da loja, recebe o comprovante já pronto do painel (https://fabi-burguer.vercel.app/painel)
# e o entrega à impressora sem conversão (modo RAW), como fazem os programas de pedidos.
#
# Só aceita conexões do próprio computador e só imprime o que vier do painel da Fabi Burguer.
#
# Uso: powershell -NoProfile -ExecutionPolicy Bypass -File fabi-impressora.ps1 [-Impressora "Nome"] [-Porta 17777]

param(
  [string]$Impressora = "",
  [int]$Porta = 17777,
  [string]$Arquivo = ""   # só para teste: grava os bytes neste arquivo em vez de imprimir
)

$ErrorActionPreference = "Stop"
$VERSAO = 1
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
  public static void Enviar(string impressora, byte[] dados, string nome, string saida) {
    IntPtr h;
    if (!OpenPrinter(impressora, out h, IntPtr.Zero)) throw new Exception("nao abriu a impressora '" + impressora + "' (erro " + Marshal.GetLastWin32Error() + ")");
    try {
      DOCINFO di = new DOCINFO(); di.pDocName = nome; di.pDataType = "RAW"; di.pOutputFile = saida;
      if (StartDocPrinter(h, 1, di) == 0) throw new Exception("a impressora recusou o trabalho (erro " + Marshal.GetLastWin32Error() + ")");
      try {
        StartPagePrinter(h);
        int escritos;
        if (!WritePrinter(h, dados, dados.Length, out escritos) || escritos != dados.Length) throw new Exception("nao enviou tudo (erro " + Marshal.GetLastWin32Error() + ")");
        EndPagePrinter(h);
      } finally { EndDocPrinter(h); }
    } finally { ClosePrinter(h); }
  }
}
"@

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

  $alvo = Get-ImpressoraAlvo
  if ($metodo -eq "GET" -and $caminho -eq "/status") {
    if ($Arquivo) { Send-Resposta $fluxo 200 "OK" @{ ok = $true; impressora = "arquivo de teste"; versao = $VERSAO } $origem; return }
    if ($alvo) { Send-Resposta $fluxo 200 "OK" @{ ok = $true; impressora = $alvo; versao = $VERSAO } $origem }
    else { Send-Resposta $fluxo 200 "OK" @{ ok = $false; versao = $VERSAO; erro = "Nenhuma impressora com o driver Generic / Text Only foi encontrada no Windows." } $origem }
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
    try {
      if ($Arquivo) { $f = [IO.File]::Open($Arquivo, 'Append'); $f.Write($dados, 0, $dados.Length); $f.Close(); $alvo = "arquivo de teste" }
      elseif (-not $alvo) { throw "nenhuma impressora com o driver Generic / Text Only foi encontrada no Windows" }
      else { [FabiRaw]::Enviar($alvo, $dados, "Fabi Burguer - pedido", $null) }
      Write-Host ("{0:HH:mm:ss}  impresso em {1} ({2} bytes)" -f (Get-Date), $alvo, $dados.Length) -ForegroundColor Green
      Send-Resposta $fluxo 200 "OK" @{ ok = $true; impressora = $alvo } $origem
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
Write-Host "Deixe esta janela aberta (pode minimizar). Para parar, feche a janela."
while ($true) {
  $cliente = $ouvinte.AcceptTcpClient()
  try { Invoke-Atender $cliente } catch { Write-Host ("{0:HH:mm:ss}  erro na conexão: {1}" -f (Get-Date), $_.Exception.Message) -ForegroundColor Red } finally { $cliente.Close() }
}
