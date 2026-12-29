package SCALAPACKAGE.feature

import java.security.SecureRandom
import java.util.{ArrayList, List => JList, Map => JMap}
import java.util.function.{IntConsumer, LongSupplier}
import SCALAPACKAGE.core.Context

// Shared option readers for the feature implementations.
object FeatureOptions {

  def foptBool(options: JMap[String, Object], key: String, dflt: Boolean): Boolean = {
    if (options == null) return dflt
    options.get(key) match { case b: java.lang.Boolean => b.booleanValue(); case _ => dflt }
  }

  def foptInt(options: JMap[String, Object], key: String, dflt: Int): Int = {
    if (options == null) return dflt
    options.get(key) match { case n: java.lang.Number => n.intValue(); case _ => dflt }
  }

  def foptNum(options: JMap[String, Object], key: String, dflt: Double): Double = {
    if (options == null) return dflt
    options.get(key) match { case n: java.lang.Number => n.doubleValue(); case _ => dflt }
  }

  def foptStr(options: JMap[String, Object], key: String, dflt: String): String = {
    if (options == null) return dflt
    options.get(key) match { case s: String if s != "" => s; case _ => dflt }
  }

  def foptMap(options: JMap[String, Object], key: String): JMap[String, Object] = {
    if (options == null) return null
    options.get(key) match { case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]; case _ => null }
  }

  def foptList(options: JMap[String, Object], key: String): JList[Object] = {
    if (options == null) return null
    options.get(key) match { case l: JList[_] => l.asInstanceOf[JList[Object]]; case _ => null }
  }

  def foptStrList(options: JMap[String, Object], key: String): JList[String] = {
    val raw = foptList(options, key)
    if (raw == null) return null
    val out = new ArrayList[String]()
    val it = raw.iterator()
    while (it.hasNext) it.next() match { case s: String => out.add(s); case _ => }
    out
  }

  // Injectable sleep (option "sleep": IntConsumer of ms), defaulting to a
  // real Thread.sleep.
  def foptSleep(options: JMap[String, Object]): IntConsumer = {
    if (options != null) options.get("sleep") match { case ic: IntConsumer => return ic; case _ => }
    (ms: Int) => if (ms > 0) {
      try Thread.sleep(ms.toLong)
      catch { case _: InterruptedException => Thread.currentThread().interrupt() }
    }
  }

  // The caller's cancellation, carried to the transport as fetchdef "signal".
  def fsignal(fetchdef: JMap[String, Object]): java.util.concurrent.Future[_] =
    if (fetchdef == null) null
    else fetchdef.get("signal") match { case f: java.util.concurrent.Future[_] => f; case _ => null }

  def fcancelled(fetchdef: JMap[String, Object]): Boolean = {
    val signal = fsignal(fetchdef)
    signal != null && signal.isDone
  }

  // Sleeps as foptSleep does, ending at once when the signal is done; true
  // when it is. An injected sleep is checked before and after.
  def fwait(options: JMap[String, Object], fetchdef: JMap[String, Object], ms: Int): Boolean = {
    val signal = fsignal(fetchdef)
    if (signal != null && signal.isDone) return true
    if (ms <= 0) return false
    val injected = options != null && options.get("sleep").isInstanceOf[IntConsumer]
    if (signal == null || injected) foptSleep(options).accept(ms)
    else {
      try signal.get(ms.toLong, java.util.concurrent.TimeUnit.MILLISECONDS)
      catch {
        case _: java.util.concurrent.TimeoutException =>
        case _: java.util.concurrent.ExecutionException =>
        case _: java.util.concurrent.CancellationException =>
        case _: InterruptedException => Thread.currentThread().interrupt()
      }
    }
    signal != null && signal.isDone
  }

  // Injectable clock (option "now": LongSupplier of ms), defaulting to the
  // wall clock.
  def foptNow(options: JMap[String, Object]): LongSupplier = {
    if (options != null) options.get("now") match { case ls: LongSupplier => return ls; case _ => }
    () => System.currentTimeMillis()
  }

  def fheaderGet(headers: JMap[String, Object], name: String): Object = {
    if (headers == null) return null
    val it = headers.entrySet().iterator()
    while (it.hasNext) {
      val e = it.next()
      if (e.getKey != null && e.getKey.equalsIgnoreCase(name)) return e.getValue
    }
    null
  }

  def fheaderHas(headers: JMap[String, Object], name: String): Boolean = {
    if (headers == null) return false
    val it = headers.keySet().iterator()
    while (it.hasNext) {
      val k = it.next()
      if (k != null && k.equalsIgnoreCase(name)) return true
    }
    false
  }

  def fheaderSetDefault(headers: JMap[String, Object], name: String, value: String): Unit = {
    if (headers == null) return
    if (fheaderHas(headers, name)) return
    headers.put(name, value)
  }

  // Names headers a feature wrote anew for this call: the cache leaves them
  // out of its key.
  def fpercall(ctx: Context, names: String*): Unit = {
    val all = new ArrayList[Object]()
    ctx.out.get("percall") match { case had: JList[_] => all.addAll(had.asInstanceOf[JList[Object]]); case _ => }
    names.foreach(name => all.add(name))
    ctx.out.put("percall", all)
  }

  def fresStatus(res: Object): Int = res match {
    case m: JMap[_, _] =>
      m.asInstanceOf[JMap[String, Object]].get("status") match { case n: java.lang.Number => n.intValue(); case _ => -1 }
    case _ => -1
  }

  def fresHeader(res: Object, name: String): String = res match {
    case m: JMap[_, _] =>
      m.asInstanceOf[JMap[String, Object]].get("headers") match {
        case hm: JMap[_, _] =>
          fheaderGet(hm.asInstanceOf[JMap[String, Object]], name) match { case s: String => s; case _ => "" }
        case _ => ""
      }
    case _ => ""
  }

  private val RANDOM = new SecureRandom()

  // The system's random source as lowercase hex digits, never all zeros. The
  // ordinary generators repeat in processes restored from one snapshot.
  def frandomHex(bytes: Int): String = {
    val buf = new Array[Byte](bytes)
    while ({ RANDOM.nextBytes(buf); buf.forall(_ == 0) }) ()
    buf.map(b => "%02x".format(b & 0xff)).mkString
  }

  def fparseInt(s: String, dflt: Int): Int = {
    try Integer.parseInt(s.trim)
    catch { case _: RuntimeException => dflt }
  }
}
