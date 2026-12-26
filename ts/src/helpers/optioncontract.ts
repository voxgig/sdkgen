import { shippedOption, shipsTarget } from './applicability'
import { resolvesBundled } from '../action/resolve'


// The option table this release generates, named by the major release that
// defines it: a target declares the table it reads as `provides: { option: N }`.
const OPTION_CONTRACT = 5


// The table a target declares it reads; an alias that declares no `provides`
// reads as its origin.
function optionContract(target: any): any {
  const own = target?.provides
  if (null != own && 'object' === typeof own && 0 < Object.keys(own).length) {
    return own.option
  }
  const origin = target?.origname
  return 'string' === typeof origin && '' !== origin && origin !== target?.name &&
    resolvesBundled(target, target.name) ? shippedOption(origin) : own?.option
}


// What a declaration other than this release's table says; '' for this release's.
function optionContractProblem(declared: any): string {
  return OPTION_CONTRACT === declared ? '' : true === declared ?
    'reads the option table of sdkgen 4 (`provides: { option: true }`)' :
    'number' === typeof declared ?
      'declares the option table of sdkgen ' + declared + ' (`provides: { option: ' + declared +
      ' }`), which this release does not generate' :
      'does not declare that it reads its options through the option table ' +
      '(`provides: { option: ' + OPTION_CONTRACT + ' }`)'
}


// Why a target that does not read this release's table is refused, and how to
// fix it; '' for one that does.
function optionContractNote(name: string, target: any): string {
  const what = optionContractProblem(optionContract(target))
  if ('' === what) {
    return ''
  }

  const pkg = 'string' === typeof target?.package ? target.package : ''
  const bundled = resolvesBundled(target, name)
  const resync = !bundled && '' !== pkg ?
    'resync it from a release of `' + pkg + '` written for sdkgen ' + OPTION_CONTRACT +
    ' (`voxgig-sdkgen package update ' + pkg + '`), or ' :
    bundled && shipsTarget(target?.origname || name) ?
      'resync it from this release (`voxgig-sdkgen target add ' + name + '`), or ' : ''

  return 'Target "' + name + '" ' + what + ', and this release generates the table of sdkgen ' +
    OPTION_CONTRACT + '. To generate it, ' + resync + 'port it to the table and declare ' +
    '`provides: { option: ' + OPTION_CONTRACT + ' }`: the 5.0.0 section of the upgrade ' +
    'guide (docs/how-to/upgrade-the-generator.md) lists what changed.'
}


export {
  OPTION_CONTRACT,
  optionContract,
  optionContractNote,
  optionContractProblem,
}
