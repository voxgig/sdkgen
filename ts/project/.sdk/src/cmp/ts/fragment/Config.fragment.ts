
import { BaseFeature } from './feature/base/BaseFeature'
// #ImportFeatures


const FEATURE_CLASS: Record<string, typeof BaseFeature> = {
  // #FeatureClasses
}


const FEATURE_PLUGINS: Record<string, any[]> = {
  // #FeaturePlugins
}


class Config {

  makeFeature(this: any, fn: string) {
    const fc = FEATURE_CLASS[fn]
    const fi = new fc()
    return fi
  }

  // False for a feature added at runtime via options.extend (station's
  // adopt path) - the constructor uses this to skip makeFeature for names
  // no generated class backs.
  hasFeature(this: any, fn: string) {
    return null != FEATURE_CLASS[fn]
  }


  // Typed as any, or the package declares the whole model to a consumer's compiler.
  main: Record<string, any> = {
    name: '$$const.Name$$',
    // #MainMeta
  }


  feature: Record<string, any> = {
    // #FeatureConfigs
  }


  options: Record<string, any> = {
    base: 'BASEURL',

    'SERVERBLOCK''AUTHBLOCK'headers: 'HEADERS',
  }


  entity: Record<string, any> = 'ENTITYMAP'
  // #ConstructConfig
}


const config = new Config()

export {
  config,
  FEATURE_PLUGINS,
}

