# A plain window with a text box, standing in for any other app. Saves what is typed into it.
param([string]$Out)
Add-Type -AssemblyName System.Windows.Forms
$form = New-Object System.Windows.Forms.Form -Property @{ Text = 'Typing target'; Width = 700; Height = 300; TopMost = $true; StartPosition = 'CenterScreen' }
$box = New-Object System.Windows.Forms.TextBox -Property @{ Multiline = $true; Dock = 'Fill'; Font = New-Object System.Drawing.Font('Segoe UI', 14) }
$box.Add_TextChanged({ [IO.File]::WriteAllText($Out, $box.Text) })
$form.Controls.Add($box)
$form.Add_Shown({ $form.Activate(); $box.Focus() })
[System.Windows.Forms.Application]::Run($form)
