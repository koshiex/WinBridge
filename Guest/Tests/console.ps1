$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$tag = 'WINBRIDGE_TEST_ID'
$form = New-Object Windows.Forms.Form
$form.StartPosition = 'CenterScreen'
$form.TopMost = $true
$form.KeyPreview = $true
$form.Text = "$tag window"
$form.ClientSize = New-Object Drawing.Size(360, 230)
$label = New-Object Windows.Forms.Label
$label.SetBounds(10, 170, 260, 40)
$label.Text = "$tag ready"
$box = New-Object Windows.Forms.Panel
$box.AccessibleName = "$tag surface"
$box.SetBounds(10, 10, 340, 150)
$box.BackColor = [Drawing.Color]::Red
$box.Add_MouseEnter({ $label.Text = "$tag hover" })
$box.Add_MouseDown({ $label.Text = "$tag clicked"; $box.BackColor = [Drawing.Color]::Lime })
$form.Add_KeyDown({
    if ($_.KeyCode -eq [Windows.Forms.Keys]::F8) {
        $label.Text = "$tag key"
        $box.BackColor = [Drawing.Color]::Blue
    }
})
$exitButton = New-Object Windows.Forms.Button
$exitButton.Text = 'Close'
$exitButton.AccessibleName = "$tag close"
$exitButton.SetBounds(270, 174, 78, 38)
$exitButton.Add_Click({ $form.Close() })
$form.Controls.AddRange(@($box, $label, $exitButton))
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 100000
$timer.Add_Tick({ $form.Close() })
$form.Add_Shown({ $form.Activate(); $timer.Start() })
try { [Windows.Forms.Application]::Run($form) }
finally { $timer.Dispose(); $form.Dispose() }
