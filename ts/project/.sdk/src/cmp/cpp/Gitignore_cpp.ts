
import {
  Content,
  File,
  cmp,
} from '@voxgig/sdkgen'


const Gitignore = cmp(async function Gitignore(_props: any) {
  File({ name: '.gitignore' }, () => {
    Content(`# Build output
test/*.out
*.o
*.out
# libsdk.a, and the flags its objects were built with (tm/cpp/Makefile)
*.a
build/

# Struct-corpus run report (written by test/struct_corpus_test.cpp)
corpus-scoreboard.json

# IDE / OS
.idea/
.vscode/
.DS_Store
`)
  })
})


export {
  Gitignore
}
