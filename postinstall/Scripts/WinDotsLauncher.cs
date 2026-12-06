// WinDotsLauncher.exe: starts a WinDots elevated task, or Terminal in a folder, without a
// console window. Start-Phase1.ps1 compiles it with Add-Type next to this file.
//
//   WinDotsLauncher.exe /task "\WinDots\Terminal (Admin)" ["argument"]
//   WinDotsLauncher.exe /terminal "folder"
//
// /task is what the Terminal (Admin), PowerShell ISE (Admin) and Boot to NixOS shortcuts and
// the "Open in Terminal (Admin)" folder menu run, from the user's unelevated token. They used
// to run conhost.exe --headless schtasks.exe, but after a restart a headless conhost started
// from Explorer ran nothing until a console had been opened once. The task is started through
// the Task Scheduler COM API, whose Run() also fills in the action's $(Arg0), which
// schtasks.exe /run can't pass.
//
// /terminal is the elevated half of "Open in Terminal (Admin)": the \WinDots\Terminal (Admin)
// Here task runs it with the folder from $(Arg0). Terminal gets the folder as its working
// directory and "-d .", not as text on its command line, where wt.exe would read any ";" in a
// folder name as a new command. A folder that doesn't exist opens the user's profile.
//
// Errors are shown in a message box, as there is no console to print them to.

using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

namespace WinDotsLauncher
{
    public static class Program
    {
        [STAThread]
        public static int Main(string[] args)
        {
            try
            {
                if (args.Length >= 2 && args[0] == "/task")
                {
                    RunTask(args[1], args.Length > 2 ? args[2] : null);
                    return 0;
                }

                if (args.Length == 2 && args[0] == "/terminal")
                {
                    OpenTerminal(args[1]);
                    return 0;
                }

                throw new ArgumentException("Usage: WinDotsLauncher.exe /task <task path> [argument] | /terminal <folder>");
            }
            catch (Exception ex)
            {
                // Late-bound COM calls wrap the real error
                Exception error = ex is TargetInvocationException && ex.InnerException != null ? ex.InnerException : ex;
                MessageBox.Show(error.Message, "WinDots", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        static object Call(object target, string name, params object[] args)
        {
            return target.GetType().InvokeMember(name, BindingFlags.InvokeMethod, null, target, args);
        }

        static void RunTask(string taskPath, string argument)
        {
            object service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service"));
            Call(service, "Connect");

            object task = Call(Call(service, "GetFolder", "\\"), "GetTask", taskPath);
            Call(task, "Run", (object)argument);
        }

        static void OpenTerminal(string folder)
        {
            if (!Directory.Exists(folder))
            {
                folder = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            }

            // Terminal's app execution alias, in this user's WindowsApps folder
            string wt = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Microsoft\WindowsApps\wt.exe");

            ProcessStartInfo info = new ProcessStartInfo(wt, "-d .");
            info.WorkingDirectory = folder;
            info.UseShellExecute = false;
            Process.Start(info);
        }
    }
}
