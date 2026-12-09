package SCALAPACKAGE.core

import java.util.{List => JList, Map => JMap}

/** One entry of a point's `args.params`, as the model declares it. */
final case class ParamDef(
  name: String,
  orig: String = null,
  `type`: String = null,
  kind: String = null,
  reqd: Boolean = false,
  example: Object = null,
)

object ParamDef {

  /** One entry of a point's `args.params`; null for one that is not a map. */
  def of(entry: Object): ParamDef = entry match {
    case m: JMap[_, _] =>
      ParamDef(text(m.get("name")), text(m.get("orig")), text(m.get("type")),
        text(m.get("kind")), java.lang.Boolean.TRUE == m.get("reqd"), m.get("example").asInstanceOf[Object])
    case _ => null
  }

  /** A point's `args.params` as records: the one place the map form becomes them. */
  def list(point: Object): Seq[ParamDef] = point match {
    case p: JMap[_, _] => p.get("args") match {
      case a: JMap[_, _] => a.get("params") match {
        case l: JList[_] => l.toArray.toSeq.map(e => of(e.asInstanceOf[Object])).filter(_ != null)
        case _ => Seq.empty
      }
      case _ => Seq.empty
    }
    case _ => Seq.empty
  }

  private def text(v: Any): String = v match { case s: String => s; case _ => null }
}
