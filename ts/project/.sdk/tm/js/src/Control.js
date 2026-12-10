
const { getprop } = require('./utility/StructUtility')


class Control {
  constructor(ctrlmap) {
    this.throw = getprop(ctrlmap, 'throw')
    this.err = getprop(ctrlmap, 'err')
    this.explain = getprop(ctrlmap, 'explain')
    this.accept = getprop(ctrlmap, 'accept')
    // Headers for this call alone, over the client's headers option.
    this.headers = getprop(ctrlmap, 'headers')
    this.signal = getprop(ctrlmap, 'signal')
    // Set by an entity's binary handle: the slot and the direction its bytes move.
    this.transfer = getprop(ctrlmap, 'transfer')
    // Called as a binary transfer moves, at most every 100 ms and once at the end.
    this.progress = getprop(ctrlmap, 'progress')
  }
}


module.exports = {
  Control,
}
