// ProjectName SDK utility: threads - work that no caller holds up.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // Runs the work on a thread of its own. The pool starts no work while
    // callers hold its threads, and adds only one or two of those a second.
    internal static Task<T> OnThread<T>(Func<T> work)
    {
        try
        {
            return Task.Factory.StartNew(work, CancellationToken.None,
                TaskCreationOptions.LongRunning | TaskCreationOptions.DenyChildAttach, TaskScheduler.Default);
        }
        catch (TaskSchedulerException)
        {
            // No thread to be had.
            return Task.Run(work);
        }
    }
}
