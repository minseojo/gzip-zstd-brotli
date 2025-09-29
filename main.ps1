# ========= 사용자 설정 =========
# 실행할 코덱 선택: 'zstd', 'gzip', 'brotli' (둘 이상 돌리려면 @('zstd','gzip','brotli'))

$codecs = @('zstd','gzip','brotli')
# $codecs = 'brotli'

# 도구 경로
$zstd   = "D:\tools\zstd-win64\zstd.exe"           # zstd.exe 경로
$pigz   = "D:\tools\pigz-win32\pigz.exe"          # pigz.exe 경로
$brotli = "D:\tools\brotli-win32\brotli.exe"        # brotli.exe 경로

# 입력/출력 베이스
$inputRoot      = "D:\implicit_tiling\songpa6\tile_content"
$outputRootBase = "D:\implicit_tiling\songpa6\output"
$csvBase        = "D:\implicit_tiling\songpa6"

# 압축 레벨/스레드
$zstdLevel   = 5            # zstd:  -1 ~ 22
$pigzLevel   = 6            # gzip:  1 ~ 9
$pigzThreads = 0            # 0이면 코어수 자동(권장). 고정하려면 예: 8
$brotliQ     = 4            # brotli: 0 ~ 11 (11은 매우 느림)

# brotliQ 압축레벨 설명#
# 레벨 0 (압축 없음): 압축을 사용하지 않습니다. 
# 레벨 1~11: 숫자가 높을수록 압축률이 높아집니다. 
# 레벨 11 (최고 압축): 가장 작은 파일 크기를 얻을 수 있지만, 압축에 가장 많은 시간이 소요됩니다. 
# 레벨 4: gzip의 기본 레벨(6)보다 더 나은 압축률과 속도를 제공하여, 많은 웹 서비스에서 균형 잡힌 설정으로 사용됩니다. 


# ==============================

function Get-LODFromRelPath([string]$relPath) {
  if ($relPath -match '^(?<lod>\d+)_') { return [int]$Matches['lod'] }
  return $null
}

foreach ($codec in $codecs) {
  if ($codec -notin @('zstd','gzip','brotli')) { Write-Warning "알 수 없는 codec: $codec"; continue }

  $ext        = switch ($codec) { 'zstd' {'.zst'} 'gzip' {'.gz'} 'brotli' {'.br'} }
  $outputRoot = Join-Path $outputRootBase "${codec}_output_temp"
  $csvPath    = Join-Path $csvBase       "${codec}_metrics.csv"
  New-Item -ItemType Directory -Force -Path $outputRoot | Out-Null

  $results = New-Object System.Collections.Generic.List[Object]
  $totalInBytes = 0L; $totalOutBytes = 0L; $totalSeconds = 0.0

  Get-ChildItem -Recurse -File $inputRoot -Filter *.glb | ForEach-Object {
    $inFile  = $_.FullName
    $inBytes = $_.Length

    # 상대 경로를 "_"로 이어붙인 출력 파일명
    $relPath = $inFile.Substring($inputRoot.Length + 1) -replace "[\\/]", "_"
    $outFile = Join-Path $outputRoot ($relPath + $ext)

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    if ($codec -eq 'zstd') {
      # zstd: -T0(모든 코어) -q(quiet) -f(덮어쓰기) -o(출력)
      & $zstd -T0 -$zstdLevel -q -f -o $outFile -- $inFile
      $exit = $LASTEXITCODE

    } elseif ($codec -eq 'gzip') {
      # pigz(gzip): -p(스레드), -<레벨>, -q, -f, -c -> 표준출력 리다이렉션
      $thr = $(if ($pigzThreads -gt 0) { "-p $pigzThreads " } else { "" })
      $cmd = "`"$pigz`" ${thr}-$pigzLevel -q -f -c -- `"$inFile`" > `"$outFile`""
      cmd /c $cmd
      $exit = $LASTEXITCODE

    } else {
      # brotli: -q <0..11>, -f(덮어쓰기), -o <출력경로> -- <입력파일>
      & $brotli -q $brotliQ -f -o "$outFile" -- "$inFile"
      $exit = $LASTEXITCODE
    }

    $sw.Stop()

    if ($exit -ne 0 -or -not (Test-Path -LiteralPath $outFile)) {
      Write-Warning "압축 실패: $inFile (codec=$codec, exit=$exit)"
      return
    }

    $outBytes = (Get-Item -LiteralPath $outFile).Length
    $sec      = [math]::Max(0.000001, $sw.Elapsed.TotalSeconds)
    $inMB     = [math]::Round($inBytes / 1MB, 3)
    $outMB    = [math]::Round($outBytes / 1MB, 3)
    $savedMB  = [math]::Round($inMB - $outMB, 3)
    $ratio    = if ($inBytes -gt 0) { 1 - ($outBytes / $inBytes) } else { 0 }
    $ratioPct = "{0:N1}%" -f ($ratio * 100)
    $lod      = Get-LODFromRelPath $relPath
    $speedMBs = $inMB / $sec

    $results.Add([pscustomobject]@{
      File        = $relPath
      Codec       = $codec
      Level       = $(if ($codec -eq 'zstd') { $zstdLevel } elseif ($codec -eq 'gzip') { $pigzLevel } else { $brotliQ })
      Threads     = $(if ($codec -eq 'zstd') { "auto" } elseif ($codec -eq 'gzip') { $(if($pigzThreads -gt 0){$pigzThreads}else{"auto"}) } else { "n/a" })
      LOD         = $lod
      InputMB     = $inMB
      OutputMB    = $outMB
      SavedMB     = $savedMB
      SavedPct    = $ratioPct
      SavedPctNum = [math]::Round($ratio * 100, 2)
      ElapsedSec  = [math]::Round($sec, 3)
      Speed       = ("{0:N2} MB/s" -f $speedMBs)
      SpeedMBs    = [math]::Round($speedMBs, 2)
    })

    $totalInBytes  += $inBytes
    $totalOutBytes += $outBytes
    $totalSeconds  += $sec

    Write-Host ("[{0}] 완료: {1} | {2} -> {3} MB | {4} | {5}s | {6:N2} MB/s" -f
      $codec, $relPath, $inMB, $outMB, $ratioPct, [math]::Round($sec,3), $speedMBs)
  }

  if ($totalInBytes -gt 0) {
    $totalInMB   = $totalInBytes  / 1MB
    $totalOutMB  = $totalOutBytes / 1MB
    $totalRatio  = 1 - ($totalOutBytes / [double]$totalInBytes)
    $avgSpeedMBs = $totalInMB / [math]::Max(0.000001, $totalSeconds)

    Write-Host "`n===== SUMMARY ($codec) ====="
    Write-Host ("Total Input : {0:N3} MB" -f $totalInMB)
    Write-Host ("Total Output: {0:N3} MB" -f $totalOutMB)
    Write-Host ("Saved       : {0:N1}%" -f ($totalRatio * 100))
    Write-Host ("Total Time  : {0:N3} s" -f $totalSeconds)
    Write-Host ("Avg Speed   : {0:N2} MB/s" -f $avgSpeedMBs)

    try {
      $results | Export-Csv -NoTypeInformation -Encoding UTF8 -Path $csvPath
      Write-Host "CSV 저장: $csvPath"
    } catch {
      Write-Warning "CSV 저장 실패: $($_.Exception.Message)"
    }
  }
}
