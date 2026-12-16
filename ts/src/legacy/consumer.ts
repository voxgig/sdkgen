/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */


type Consumer = { surface: string, consumes: string }

// What each bundled consumer was and wrapped before its definition declared
// `surface` and `consumes`.
const CONSUMERS: Record<string, Consumer> = {
  'go-cli': { surface: 'cli', consumes: 'go' },
  'go-mcp': { surface: 'mcp', consumes: 'go' },
  'py-data': { surface: 'data', consumes: 'py' },
}


function legacyConsumer(origin: string): Consumer {
  return Object.prototype.hasOwnProperty.call(CONSUMERS, origin) ?
    CONSUMERS[origin] : { surface: '', consumes: '' }
}


export {
  legacyConsumer,
}
