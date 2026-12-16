import { test, describe } from 'node:test'
import { deepStrictEqual } from 'node:assert'

import { KIT } from '@voxgig/apidef'

import { rootReadme } from './generateharness'


// The list lines of the root README's Upstream API section, for a model whose
// contact, servers and home page are only those given.
async function upstream(info: any, text: any = {}): Promise<string[]> {
  const readme = await rootReadme('', (model: any) => {
    const kit = model.main[KIT]
    kit.info = { ...kit.info, contact: undefined, servers: undefined, homepage: undefined, ...info }
    kit.text = { ...(kit.text || {}), ...text }
  })
  const section = readme.split('## Upstream API')[1].split('\n## ')[0]
  return section.split('\n').filter((line) => line.startsWith('- '))
}


describe('the Upstream API section of the root README', () => {

  test('a server URL is shown as code, since an API need not answer at it', async () => {
    deepStrictEqual(await upstream({ servers: [{ url: 'https://api.example.com/inference/v1' }] }),
      ['- Upstream API: `https://api.example.com/inference/v1`'])
  })

  test('a templated server URL is shown as code', async () => {
    deepStrictEqual(await upstream({ servers: [{ url: 'https://{instance}.example.com/api' }] }),
      ['- Upstream API: `https://{instance}.example.com/api`'])
  })

  test('a contact URL is linked, ahead of the server URL', async () => {
    deepStrictEqual(await upstream({
      contact: { url: 'https://example.com/contact' }, servers: [{ url: 'https://api.example.com/v1' }],
    }), ['- Upstream API: [https://example.com/contact](https://example.com/contact)'])
  })

  test('a home page is linked', async () => {
    deepStrictEqual(await upstream({ homepage: 'https://example.com/' }),
      ['- Upstream API: [https://example.com/](https://example.com/)'])
  })

  test('the documentation is linked beside a server URL', async () => {
    deepStrictEqual(await upstream({ servers: [{ url: 'https://api.example.com/v1' }] },
      { docs_url: 'https://docs.example.com/' }), [
      '- Upstream API: `https://api.example.com/v1`',
      '- Documentation: [https://docs.example.com/](https://docs.example.com/)',
    ])
  })
})
