

const { clean, cleanAdd, cleanAddCall, cleanSecret } = require('./CleanUtility')
const { CODEC } = require('./codec')
const { cleanExplain, done } = require('./DoneUtility')
const { makeError } = require('./MakeErrorUtility')
const { featureAdd } = require('./FeatureAddUtility')
const { featureHook } = require('./FeatureHookUtility')
const { featureInit } = require('./FeatureInitUtility')
const { fetcher } = require('./FetcherUtility')
const { makeFetchDef } = require('./MakeFetchDefUtility')
const { makeContext } = require('./MakeContextUtility')
const { makeOptions } = require('./MakeOptionsUtility')
const { makeRequest } = require('./MakeRequestUtility')
const { makeResponse } = require('./MakeResponseUtility')
const { makeResult } = require('./MakeResultUtility')
const { makePoint } = require('./MakePointUtility')
const { makeSpec } = require('./MakeSpecUtility')
const { graphqlBody, graphqlErrors, GRAPHQL_CONTENT_TYPE } = require('./GraphqlUtility')
const { makeUrl } = require('./MakeUrlUtility')
const { param } = require('./ParamUtility')
const { prepareAuth } = require('./PrepareAuthUtility')
const { prepareBody } = require('./PrepareBodyUtility')
const { prepareHeaders } = require('./PrepareHeadersUtility')
const { prepareMethod } = require('./PrepareMethodUtility')
const { prepareParams } = require('./PrepareParamsUtility')
const { preparePath } = require('./PreparePathUtility')
const { prepareQuery } = require('./PrepareQueryUtility')
const { resultBasic } = require('./ResultBasicUtility')
const { resultBody } = require('./ResultBodyUtility')
const { resultHeaders } = require('./ResultHeadersUtility')
const { transformRequest } = require('./TransformRequestUtility')
const { transformResponse } = require('./TransformResponseUtility')

const { StructUtility } = require('./StructUtility')


class Utility {

  clean = clean
  cleanAdd = cleanAdd
  cleanAddCall = cleanAddCall
  cleanSecret = cleanSecret
  cleanExplain = cleanExplain
  done = done
  makeError = makeError
  featureAdd = featureAdd
  featureHook = featureHook
  featureInit = featureInit
  fetcher = fetcher
  makeFetchDef = makeFetchDef
  makeContext = makeContext
  makeOptions = makeOptions
  makeRequest = makeRequest
  makeResponse = makeResponse
  makeResult = makeResult
  makePoint = makePoint
  makeSpec = makeSpec
  graphqlBody = graphqlBody
  graphqlErrors = graphqlErrors
  GRAPHQL_CONTENT_TYPE = GRAPHQL_CONTENT_TYPE
  makeUrl = makeUrl
  param = param
  prepareAuth = prepareAuth
  prepareBody = prepareBody
  prepareHeaders = prepareHeaders
  prepareMethod = prepareMethod
  prepareParams = prepareParams
  preparePath = preparePath
  prepareQuery = prepareQuery
  resultBasic = resultBasic
  resultBody = resultBody
  resultHeaders = resultHeaders
  transformRequest = transformRequest
  transformResponse = transformResponse

  // The body codecs this SDK was generated with; see codec/index.
  /** @type {Record<string, any>} */
  codec = CODEC
  /** @type {(ctx: any) => string} */
  multipartBoundary = CODEC.multipartBoundary

  struct = new StructUtility()
}


module.exports = {
  Utility
}
