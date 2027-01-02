package KOTLINPACKAGE.utility

import java.util.concurrent.Callable
import java.util.concurrent.CancellationException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.ForkJoinPool
import java.util.concurrent.ForkJoinTask
import java.util.concurrent.Future
import java.util.concurrent.FutureTask
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

// Threads of the SDK's own, and waits that run nothing else meanwhile. A
// worker of the common pool that waits for a future runs other tasks of its
// queue on top of the wait, and one can be a call that needs what is beneath.
object Threads {

  private val POLL = TimeUnit.MILLISECONDS.toNanos(10)

  // Queues nothing: work gets an idle thread or a new one, which takes nothing
  // of the call that it is made for, since it serves other calls next.
  private val own = Executors.newCachedThreadPool { work ->
    val thread = Thread(null, work, "sdk-call", 0, false)
    thread.contextClassLoader = ClassLoader.getSystemClassLoader()
    thread.isDaemon = true
    thread
  }

  fun start(work: Runnable) {
    try {
      own.execute(work)
    } catch (e: OutOfMemoryError) {
      // No thread to be had, but the common pool has some.
      ForkJoinPool.commonPool().execute(work)
    }
  }

  // Waits for the latch, for `ms` at most, or until the signal is done. A
  // pool gets another worker for the time.
  fun await(latch: CountDownLatch, ms: Long, signal: Future<*>?) {
    val wait = Wait(latch, TimeUnit.MILLISECONDS.toNanos(ms), signal)
    try {
      ForkJoinPool.managedBlock(wait)
    } catch (e: Throwable) {
      if (e !is RejectedExecutionException && e !is OutOfMemoryError) throw e
      // The pool has none left to give.
      wait.block()
    }
  }

  // What the work gives, from another thread, which is interrupted once the
  // signal is done or this thread is. What it gave by then is taken, for the
  // caller to let go.
  fun <T> call(signal: Future<*>?, work: Callable<T>): T {
    val task = Task(work)
    start(task)
    try {
      await(task.ended, Long.MAX_VALUE, signal)
    } finally {
      task.cancel(true)
    }
    if (task.isCancelled) {
      throw CancellationException("request aborted")
    }
    try {
      return task.get()
    } catch (e: ExecutionException) {
      throw e.cause ?: e
    }
  }

  // Runs the work to its end, off a worker of a pool: the tasks that such a
  // worker runs on top of a wait could need the work's result, or get an
  // interrupt meant for it. Any other caller runs it itself, and keeps its
  // locks and its thread's values.
  fun <T> offPool(work: Callable<T>): T =
    if (ForkJoinTask.inForkJoinPool()) apart(work) else work.call()

  // Runs the work to its end on a thread of its own, which an interrupt of
  // this one is passed on to.
  private fun <T> apart(work: Callable<T>): T {
    val task = Task(work)
    val thread = Thread(task, "sdk-call")
    thread.isDaemon = true
    try {
      thread.start()
    } catch (e: OutOfMemoryError) {
      task.run()
    }
    var interrupted = false
    while (0L < task.ended.count) {
      try {
        await(task.ended, Long.MAX_VALUE, null)
      } catch (e: InterruptedException) {
        interrupted = true
        thread.interrupt()
      }
    }
    try {
      return task.get()
    } catch (e: ExecutionException) {
      throw e.cause ?: e
    } finally {
      if (interrupted) {
        Thread.currentThread().interrupt()
      }
    }
  }

  private class Task<T>(work: Callable<T>) : FutureTask<T>(work) {
    val ended = CountDownLatch(1)

    override fun done() {
      this.ended.countDown()
    }
  }

  private class Wait(
    private val latch: CountDownLatch, private val nanos: Long, private val signal: Future<*>?,
  ) : ForkJoinPool.ManagedBlocker {
    private val start = System.nanoTime()

    private fun left(): Long = this.nanos - (System.nanoTime() - this.start)

    override fun isReleasable(): Boolean =
      this.latch.count == 0L || left() <= 0 || true == this.signal?.isDone

    override fun block(): Boolean {
      while (!isReleasable) {
        this.latch.await(if (this.signal == null) left() else minOf(left(), POLL),
          TimeUnit.NANOSECONDS)
      }
      return true
    }
  }
}
