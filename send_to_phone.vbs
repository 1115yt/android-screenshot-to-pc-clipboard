Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
psScript = fso.BuildPath(scriptDir, "send_to_phone.ps1")

Set args = WScript.Arguments
cmd = "powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & psScript & """"
For i = 0 To args.Count - 1
    a = Replace(args(i), """", """""")
    cmd = cmd & " """ & a & """"
Next
CreateObject("WScript.Shell").Run cmd, 0, False
