import type { Language } from './language';
declare function canonKey(sentinel: unknown): string;
declare function canonScalarKey(sentinel: unknown): string;
declare function canonToType(sentinel: unknown, language: Language): string;
export { canonToType, canonKey, canonScalarKey, };
