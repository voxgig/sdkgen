"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.paramAncestors = paramAncestors;
exports.hasParamAncestors = hasParamAncestors;
exports.mapAncestorEntities = mapAncestorEntities;
// An entry of `relations.ancestors` that is not a list reads as a chain of one.
function ancestorChains(entity) {
    const ancestors = entity?.relations?.ancestors;
    return Array.isArray(ancestors) ?
        ancestors.map((chain) => Array.isArray(chain) ? chain : [chain]) : [];
}
// A string is a link by path parameter, the only kind an older model holds.
function paramLinkEntity(link) {
    if ('string' === typeof link) {
        return link;
    }
    return 'param' === link?.kind && 'string' === typeof link.entity ? link.entity : undefined;
}
function paramAncestors(entity) {
    return ancestorChains(entity)
        .map((chain) => chain.map(paramLinkEntity)
        .filter((ref) => null != ref))
        .filter((chain) => 0 < chain.length);
}
function hasParamAncestors(entity) {
    return 0 < paramAncestors(entity).length;
}
// Every link's entity reference, whatever the link's kind.
function mapAncestorEntities(entity, rename) {
    const ancestors = entity?.relations?.ancestors;
    if (!Array.isArray(ancestors)) {
        return;
    }
    const renamed = (link) => {
        if ('string' === typeof link) {
            return rename(link);
        }
        if (null == link || 'object' !== typeof link || 'string' !== typeof link.entity) {
            return link;
        }
        const to = rename(link.entity);
        return to === link.entity ? link : { ...link, entity: to };
    };
    entity.relations.ancestors = ancestors.map((chain) => Array.isArray(chain) ? chain.map(renamed) : renamed(chain));
}
//# sourceMappingURL=ancestors.js.map