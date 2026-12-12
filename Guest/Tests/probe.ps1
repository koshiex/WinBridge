# Launched in an ordinary user session on a disposable VM. Never changes system settings.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
[Windows.Forms.Application]::EnableVisualStyles()

$tag = 'WINBRIDGE_TEST_ID'
$form = New-Object Windows.Forms.Form
$form.Width = 440
$form.Height = 235
# Windows may expose the standard title bar and the form with the same name.
$form.Text = "$tag window"
$status = New-Object Windows.Forms.Label
$status.Text = "$tag ready"
$status.SetBounds(20, 163, 360, 22)
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.StartPosition = 'CenterScreen'

$inputBox = New-Object Windows.Forms.TextBox
$inputBox.AccessibleName = "$tag editor"
$inputBox.SetBounds(20, 24, 360, 45)
$inputBox.Add_MouseDown({ $status.Text = "$tag clicked" })
$inputBox.Add_TextChanged({
    if ($inputBox.Text -ceq 'Проверка') { $status.Text = "$tag typed" }
    if ($inputBox.Text -ceq 'UI Automation') { $status.Text = "$tag set" }
})

$invoke = New-Object Windows.Forms.Button
$invoke.Text = "$tag invoke"
$invoke.AccessibleName = $invoke.Text
$invoke.SetBounds(20, 70, 360, 36)
$invoke.Add_Click({ $status.Text = "$tag invoked" })

$close = New-Object Windows.Forms.Button
$close.Text = "$tag close"
$close.AccessibleName = $close.Text
$close.SetBounds(20, 118, 360, 36)
$close.Add_Click({ $form.Close() })

$form.Controls.AddRange(@($inputBox, $invoke, $close, $status))
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 120000
$timer.Add_Tick({ $form.Close() })
$form.Add_Shown({ $timer.Start(); $form.Activate(); $inputBox.Focus() | Out-Null })
try {
    [Windows.Forms.Application]::Run($form)
} finally {
    $timer.Dispose()
    $form.Dispose()
}
