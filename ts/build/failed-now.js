/* Copyright (c) 2026 Voxgig Ltd, MIT License */

// A test reporter that writes each failed test with its error as it fails. The others
// give the errors at the end, which a job stopped at its time limit never reaches.

const { inspect } = require('node:util')


function failure(data) {
  const error = data.details?.error
  if ('suite' === data.details?.type || 'subtestsFailed' === error?.failureType) {
    return ''
  }
  const cause = error?.cause ?? error
  return '\nFAILED NOW: ' + data.name + '\n' +
    ('string' === typeof cause?.message ? cause.message : inspect(cause)) + '\n\n'
}


module.exports = async function* failedNow(source) {
  for await (const { type, data } of source) {
    if ('test:fail' === type) {
      yield failure(data)
    }
  }
}
