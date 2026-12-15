import type { DirectRoute } from '../helpers/opShape';
import type { EntityExample, ErrorsWording } from '../helpers/wording';
declare const TS_ENTITY: (fence: string) => ({ call, op }: EntityExample) => string;
declare const TS_DIRECT: (fence: string) => (r: DirectRoute) => string;
declare const LANGS: Record<string, ErrorsWording>;
export { TS_ENTITY, TS_DIRECT, LANGS, };
