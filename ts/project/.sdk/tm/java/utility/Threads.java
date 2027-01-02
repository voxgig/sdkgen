package JAVAPACKAGE.utility;

import java.util.concurrent.Callable;
import java.util.concurrent.CancellationException;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ForkJoinPool;
import java.util.concurrent.ForkJoinTask;
import java.util.concurrent.Future;
import java.util.concurrent.FutureTask;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.function.Supplier;

// Threads of the SDK's own, and waits that run nothing else meanwhile. A
// worker of the common pool that waits for a future runs other tasks of its
// queue on top of the wait, and one can be a call that needs what is beneath.
public final class Threads {

  private static final long POLL = TimeUnit.MILLISECONDS.toNanos(10);

  // Queues nothing: work gets an idle thread or a new one, which takes nothing
  // of the call that it is made for, since it serves other calls next.
  private static final ExecutorService OWN = Executors.newCachedThreadPool((work) -> {
    Thread thread = new Thread(null, work, "sdk-call", 0, false);
    thread.setContextClassLoader(ClassLoader.getSystemClassLoader());
    thread.setDaemon(true);
    return thread;
  });

  private Threads() {}

  public static void start(Runnable work) {
    try {
      OWN.execute(work);
    }
    catch (OutOfMemoryError e) {
      // No thread to be had, but the common pool has some.
      ForkJoinPool.commonPool().execute(work);
    }
  }

  // Waits for the latch, for `ms` at most, or until the signal is done. A
  // pool gets another worker for the time.
  public static void await(CountDownLatch latch, long ms, Future<?> signal)
      throws InterruptedException {
    Wait wait = new Wait(latch, TimeUnit.MILLISECONDS.toNanos(ms), signal);
    try {
      ForkJoinPool.managedBlock(wait);
    }
    catch (RejectedExecutionException | OutOfMemoryError e) {
      // The pool has none left to give.
      wait.block();
    }
  }

  // What the work gives, from another thread, which is interrupted once the
  // signal is done or this thread is. What it gave by then is taken, for the
  // caller to let go.
  static <T> T call(Callable<T> work, Future<?> signal) throws Exception {
    Task<T> task = new Task<>(work);
    start(task);
    try {
      await(task.ended, Long.MAX_VALUE, signal);
    }
    finally {
      task.cancel(true);
    }
    if (task.isCancelled()) {
      throw new CancellationException("request aborted");
    }
    try {
      return task.get();
    }
    catch (ExecutionException e) {
      throw e.getCause() instanceof Exception ? (Exception) e.getCause() : e;
    }
  }

  // Runs the work to its end, off a worker of a pool: the tasks that such a
  // worker runs on top of a wait could need the work's result, or get an
  // interrupt meant for it. Any other caller runs it itself, and keeps its
  // locks and its thread's values.
  public static <T> T offPool(Supplier<T> work) {
    return ForkJoinTask.inForkJoinPool() ? apart(work) : work.get();
  }

  // Runs the work to its end on a thread of its own, which an interrupt of
  // this one is passed on to.
  private static <T> T apart(Supplier<T> work) {
    Task<T> task = new Task<>(work::get);
    Thread thread = new Thread(task, "sdk-call");
    thread.setDaemon(true);
    try {
      thread.start();
    }
    catch (OutOfMemoryError e) {
      task.run();
    }
    boolean interrupted = false;
    while (0 < task.ended.getCount()) {
      try {
        await(task.ended, Long.MAX_VALUE, null);
      }
      catch (InterruptedException e) {
        interrupted = true;
        thread.interrupt();
      }
    }
    try {
      return task.get();
    }
    catch (InterruptedException e) {
      throw new IllegalStateException(e);
    }
    catch (ExecutionException e) {
      throw Threads.<RuntimeException>thrown(e.getCause());
    }
    finally {
      if (interrupted) {
        Thread.currentThread().interrupt();
      }
    }
  }

  // Throws it as it is: code in Kotlin throws checked exceptions undeclared.
  @SuppressWarnings("unchecked")
  private static <E extends Throwable> E thrown(Throwable cause) throws E {
    throw (E) cause;
  }

  private static final class Task<T> extends FutureTask<T> {
    final CountDownLatch ended = new CountDownLatch(1);

    Task(Callable<T> work) {
      super(work);
    }

    @Override
    protected void done() {
      this.ended.countDown();
    }
  }

  private static final class Wait implements ForkJoinPool.ManagedBlocker {
    private final CountDownLatch latch;
    private final long nanos;
    private final Future<?> signal;
    private final long start = System.nanoTime();

    Wait(CountDownLatch latch, long nanos, Future<?> signal) {
      this.latch = latch;
      this.nanos = nanos;
      this.signal = signal;
    }

    private long left() {
      return this.nanos - (System.nanoTime() - this.start);
    }

    @Override
    public boolean isReleasable() {
      return this.latch.getCount() == 0 || left() <= 0
          || (this.signal != null && this.signal.isDone());
    }

    @Override
    public boolean block() throws InterruptedException {
      while (!isReleasable()) {
        this.latch.await(this.signal == null ? left() : Math.min(left(), POLL),
            TimeUnit.NANOSECONDS);
      }
      return true;
    }
  }
}
