type DiagramBox = {
    name: string;
    more: number;
};
type DiagramLink = {
    from: string;
    to: string;
    kind: string;
};
type DiagramArea = {
    name: string;
    title: string;
    count: number;
};
type DiagramCell = {
    kind: 'entity' | 'area' | 'rest';
    name: string;
};
type EntityDiagram = {
    form: 'none' | 'all' | 'parents' | 'flat';
    boxes: DiagramBox[];
    links: DiagramLink[];
    areas: DiagramArea[];
    rest: number;
    rows: DiagramCell[][];
    kinds: string[];
    href: string;
    drawn: number;
    total: number;
};
declare function diagramAnchor(name: string): string;
declare function entityDiagram(entity: any, draw?: boolean, href?: string): EntityDiagram;
export type { EntityDiagram, DiagramBox, DiagramLink, DiagramArea, DiagramCell, };
export { entityDiagram, diagramAnchor, };
