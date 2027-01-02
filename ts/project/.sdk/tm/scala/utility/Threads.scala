package SCALAPACKAGE.utility

import java.util.concurrent.{CancellationException, CountDownLatch, ExecutionException, Executors,
  ForkJoinPool, Future, FutureTask, RejectedExecutionException, TimeUnit}

// Threads of the SDK's own, and waits that run nothing else meanwhile. A
// worker of the common pool that waits for a future runs other tasks of its
// queue on top of the wait, and one can be a call that needs what is beneath.
object Threads {

  private val Poll = TimeUnit.MILLISECONDS.toNanos(10L)

  // Queues nothing: work gets an idle thread or a new one, which takes nothing
  // of the call that it is made for, since it serves other calls next.
  private val own = Executors.newCachedThreadPool((work: Runnable) => {
    val thread = new Thread(null, work, "sdk-call", 0L, false)
    thread.setContextClassLoader(ClassLoader.getSystemClassLoader)
    thread.setDaemon(true)
    thread
  })

  def start(work: Runnable): Unit =
    try own.execute(work)
    // No thread to be had.
    catch { case _: OutOfMemoryError => work.run() }

  // Waits for the latch, for `ms` at most, or until the signal is done. A
  // pool gets another worker for the time.
  def await(latch: CountDownLatch, ms: Long, signal: Future[_]): Unit = {
    val wait = new Wait(latch, TimeUnit.MILLISECONDS.toNanos(ms), signal)
    try ForkJoinPool.managedBlock(wait)
    // The pool has none left to give.
    catch { case _: RejectedExecutionException => wait.block() }
  }

  // What the work gives, from another thread, which is interrupted once the
  // signal is done or this thread is.
  def call[T](signal: Future[_], work: () => T): T = {
    val task = new Task(work)
    start(task)
    try await(task.ended, Long.MaxValue, signal)
    finally task.cancel(true)
    if (signal != null && signal.isDone) throw new CancellationException("request aborted")
    task.result()
  }

  // Runs the work to its end on a thread of its own, which an interrupt of
  // this one is passed on to.
  def apart[T](work: () => T): T = {
    val task = new Task(work)
    val thread = new Thread(task, "sdk-call")
    thread.setDaemon(true)
    try thread.start()
    catch { case _: OutOfMemoryError => task.run() }
    var interrupted = false
    while (0L < task.ended.getCount)
      try await(task.ended, Long.MaxValue, null)
      catch {
        case _: InterruptedException =>
          interrupted = true
          thread.interrupt()
      }
    try task.result()
    finally if (interrupted) Thread.currentThread().interrupt()
  }

  private final class Task[T](work: () => T) extends FutureTask[T](() => work()) {
    val ended = new CountDownLatch(1)

    override def done(): Unit = ended.countDown()

    def result(): T =
      try get()
      catch { case e: ExecutionException => throw (if (e.getCause != null) e.getCause else e) }
  }

  private final class Wait(latch: CountDownLatch, nanos: Long, signal: Future[_])
      extends ForkJoinPool.ManagedBlocker {
    private val start = System.nanoTime()

    private def left: Long = nanos - (System.nanoTime() - start)

    def isReleasable(): Boolean =
      latch.getCount == 0L || left <= 0L || (signal != null && signal.isDone)

    def block(): Boolean = {
      while (!isReleasable())
        latch.await(if (signal == null) left else Math.min(left, Poll), TimeUnit.NANOSECONDS)
      true
    }
  }
}
