
import {
  Content,
  File,
  cmp,
} from '@voxgig/sdkgen'


// Emits the scala-cli project config (project.scala). The generated SDK is a
// plain-source scala-cli project: no sbt/mill build, no third-party runtime
// dependencies (struct + JSON are vendored, HTTP is the JDK HttpClient).

// The options of the JVM `scala-cli run` starts. tm/scala/Makefile gives the
// JVMs it starts itself the same ones.
const RUN_JVM = ['-Xmx1g', '-XX:+UseSerialGC']

const Package = cmp(async function Package(_props: any) {
  File({ name: 'project.scala' }, () => {
    Content(`//> using scala "3.7.3"
//> using javaOpt ${RUN_JVM.map((opt) => JSON.stringify(opt)).join(' ')}
`)
  })
})


export {
  Package
}
