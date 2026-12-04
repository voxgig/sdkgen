#!/usr/bin/env python3
# A local stand-in for the Clojure CLI over the system's clojure jars, for
# the one form the lanes use: clojure -M:<alias> [args...], run in an SDK's root.
import os, re, sys
args = sys.argv[1:]
if not args or not (args[0].startswith('-M:') or '-M' == args[0]):
    sys.stderr.write('clojure (local stand-in): only -M:<alias> and -M <script> are supported, got %r\n' % (args,))
    sys.exit(64)
alias, rest = args[0][3:], args[1:]
edn = open('deps.edn').read()
strs = lambda text: [m.replace('\\"', '"').replace('\\\\', '\\') for m in re.findall(r'"((?:[^"\\]|\\.)*)"', text)]
paths = strs(re.search(r':paths \[([^\]]*)\]', edn).group(1))
jars = ['/usr/share/java/clojure.jar', '/usr/share/java/spec.alpha.jar', '/usr/share/java/core.specs.alpha.jar']
env = {k: v for k, v in os.environ.items() if k not in ('JAVA_TOOL_OPTIONS', '_JAVA_OPTIONS')}
if '' == alias:
    # -M <script> [args]: clojure.main over the project's own paths.
    os.execvpe('java', ['java', '-cp', ':'.join(jars + paths), 'clojure.main'] + rest, env)
body = re.search(r':' + re.escape(alias) + r'\s*\{(.*?)\}', edn, re.S)
if not body:
    sys.stderr.write('clojure (local stand-in): no alias %s in deps.edn\n' % alias)
    sys.exit(64)
extra = re.search(r':extra-paths \[([^\]]*)\]', body.group(1))
main = re.search(r':main-opts \[(.*)\]', body.group(1), re.S)
jars = ['/usr/share/java/clojure.jar', '/usr/share/java/spec.alpha.jar', '/usr/share/java/core.specs.alpha.jar']
cp = ':'.join(jars + paths + (strs(extra.group(1)) if extra else []))
env = {k: v for k, v in os.environ.items() if k not in ('JAVA_TOOL_OPTIONS', '_JAVA_OPTIONS')}
os.execvpe('java', ['java', '-cp', cp, 'clojure.main'] + (strs(main.group(1)) if main else []) + rest, env)
