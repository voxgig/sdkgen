type OmittedMembers = {
    skip: (typeName: string, name: string) => void;
    report: () => void;
};
declare function omittedMembers(log: any, target: string, why: string): OmittedMembers;
export type { OmittedMembers, };
export { omittedMembers, };
