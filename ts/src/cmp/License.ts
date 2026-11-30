import { Content, File } from 'jostraca'
import { cmp } from '../helpers/component'

import { nonAffiliation, packageVersion, publisherInfo } from '../helpers/packageMeta'


// Root MIT LICENSE for the generated SDK repo. The copyright holder is the
// publisher (`main.kit.publisher`, Voxgig unless the model names another):
// this is an unofficial, generated SDK, so it is NOT attributed to the
// upstream API owner.
//
// THE LICENSE FILE IS THE MIT TEXT AND NOTHING ELSE. The non-affiliation note
// used to be appended after a rule, so that the licence file itself carried
// the disclosure. The cost of that was invisible from inside the repo and
// obvious from outside it: GitHub's licence detection matches the file against
// known licence texts, and the extra paragraph made every generated repo in
// the fleet report `NOASSERTION` / "Other" in its sidebar and API. An SDK
// offered to a prospect as "MIT licensed" that GitHub labels "Other" argues
// against itself.
//
// The disclosure is not lost. It leads the README, and it now has its own
// NOTICE file, which is the conventional home for exactly this and is not
// parsed as a licence.
function licenseText(model: any): string {
  const year = (model.const && model.const.year) || new Date().getFullYear()
  return `MIT License

Copyright (c) ${year} ${publisherInfo(model).name}

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
`
}


const License = cmp(function License(props: any) {
  const { ctx$ } = props
  const { model } = ctx$

  File({ name: 'LICENSE' }, () => {
    Content(licenseText(model))
  })

  File({ name: 'NOTICE' }, () => {
    Content(`${nonAffiliation(model)}
`)
  })
})


// A port's own LICENSE and VERSION, written at every generate: a template copied
// at add would keep the year and the version it was copied with.
const TargetLicense = cmp(function TargetLicense(props: any) {
  File({ name: 'LICENSE' }, () => {
    Content(licenseText(props.ctx$.model))
  })
})


const TargetVersion = cmp(function TargetVersion(props: any) {
  const { target, ctx$ } = props
  File({ name: 'VERSION' }, () => {
    Content(packageVersion(ctx$.model, target.name) + '\n')
  })
})


// For the port's template Copy: a copy left in `.sdk/tm` would win over these.
const LICENSE_EXCLUDE = /^LICENSE$/
const VERSION_EXCLUDE = /^VERSION$/


export {
  License,
  TargetLicense,
  TargetVersion,
  LICENSE_EXCLUDE,
  VERSION_EXCLUDE,
}
