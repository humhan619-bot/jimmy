$ErrorActionPreference = 'Stop'
$prompt = $env:PROMPT
if (-not $prompt) { throw 'No prompt given' }
New-Item -ItemType Directory -Force work | Out-Null
Set-Location work

function Run($exe, $argList) {
    & $exe @argList
    if ($LASTEXITCODE -ne 0) { throw "$exe failed" }
}

# 1. Plan the video with Groq
$instruction = 'You are a professional video director. Return ONLY JSON like {"title":"...","scenes":[{"search":"2-3 word stock footage query","narration":"1-2 engaging sentences"}]} with exactly 8 scenes for this video idea: '
$body = @{
    model = 'openai/gpt-oss-120b'
    messages = @(@{ role = 'user'; content = $instruction + $prompt })
    response_format = @{ type = 'json_object' }
} | ConvertTo-Json -Depth 10
$r = Invoke-RestMethod -Method Post -ContentType 'application/json' -Body $body `
    -Uri 'https://api.groq.com/openai/v1/chat/completions' `
    -Headers @{ Authorization = "Bearer $env:GROQ_API_KEY" }
$plan = $r.choices[0].message.content | ConvertFrom-Json
Write-Host "Title: $($plan.title)"

# 2. Build each scene: footage + voiceover
$i = 0
foreach ($scene in $plan.scenes) {
    $i++
    $q = [uri]::EscapeDataString($scene.search)
    $s = Invoke-RestMethod -Uri "https://pixabay.com/api/videos/?key=$($env:PIXABAY_API_KEY)&q=$q&per_page=5&safesearch=true"
    if (-not $s.hits -or $s.hits.Count -eq 0) { Write-Host "No footage for scene $i, skipping"; continue }
    $v = $s.hits[0].videos
    $pick = $null
    foreach ($size in 'large','medium','small') {
        if ($v.$size -and $v.$size.url) { $pick = $v.$size; break }
    }
    if (-not $pick) { Write-Host "No usable file for scene $i, skipping"; continue }
    Invoke-WebRequest -Uri $pick.url -OutFile "clip$i.mp4"

    Run 'python3' @('-m','edge_tts','--voice','en-GB-RyanNeural','--rate=-10%','--text',$scene.narration,'--write-media',"voice$i.mp3")
    $dur = [double](& ffprobe -v error -show_entries format=duration -of csv=p=0 "voice$i.mp3") + 0.5

    Run 'ffmpeg' @('-y','-stream_loop','-1','-i',"clip$i.mp4",'-i',"voice$i.mp3",'-t',"$dur",
        '-vf','scale=1920:1080:force_original_aspect_ratio=increase,crop=1920:1080,fps=30,format=yuv420p',
        '-map','0:v','-map','1:a','-c:v','libx264','-preset','medium','-crf','18','-c:a','aac',"scene$i.mp4")
    "file 'scene$i.mp4'" | Add-Content list.txt
}

# 3. Join all scenes
Run 'ffmpeg' @('-y','-f','concat','-safe','0','-i','list.txt','-c','copy','final.mp4')

# 4. Publish as a GitHub Release
$tag = 'jimmy-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
Run 'gh' @('release','create',$tag,'final.mp4','--repo',$env:GITHUB_REPOSITORY,'--title',$plan.title,'--notes',$prompt)
Write-Host "DONE: https://github.com/$($env:GITHUB_REPOSITORY)/releases/tag/$tag"


