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
type EntityDiagram = {
    form: 'none' | 'all' | 'parents' | 'areas';
    boxes: DiagramBox[];
    links: DiagramLink[];
    rows: string[][];
    areas: DiagramArea[];
    arearows: string[][];
    also: string[];
    drawn: number;
    total: number;
};
declare function entityDiagram(entity: any, draw?: boolean): EntityDiagram;
export type { EntityDiagram, DiagramBox, DiagramLink, DiagramArea, };
export { entityDiagram, };
