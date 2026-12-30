import type { ExampleInput } from './exampleCall';
import type { PrimaryCall } from './opExample';
import type { DirectRoute } from './opShape';
import type { OptionPairs } from './optionkey';
type EntityExample = ExampleInput & {
    call: PrimaryCall;
};
type ErrorMembers = {
    code: string;
    status: string;
    missing: string;
    message: string;
    reach?: string;
};
type ErrorsWording = {
    entity?: (x: EntityExample) => string;
    error?: (Name: string) => ErrorMembers;
    direct?: string | ((route: DirectRoute, model: any) => string);
    feature?: boolean;
};
type GraphqlExample = {
    Name: string;
    text: string;
    vars: Record<string, string>;
    model: any;
    target: any;
};
type GraphqlWording = {
    method: string;
    direct: string;
    signature: (Name: string) => string;
    types: [string, string, string];
    row: (Name: string) => [string, string];
    example: (x: GraphqlExample) => string;
    err?: string;
};
type StateExample = ExampleInput & {
    eName: string;
    eLower: string;
    arg: string;
    matchIdF: string | null;
    idLit: string;
    matchHeld: string | null;
};
type ExplanationWording = {
    featureKind: string | ((model: any) => string);
    entityState?: (x: StateExample) => string;
    direct?: string;
};
type StationWording = {
    port?: boolean;
    connect?: boolean;
    registers?: boolean;
    frontDoor?: boolean;
    tagged?: boolean;
    envSecret?: boolean;
    file?: boolean;
    vendored?: boolean;
    peerInstall?: (lib: string) => string;
    checkout?: string;
    loader?: null | ((Name: string) => string);
    bootstrap?: (pkg: string) => string;
    options?: string;
    prepare?: string;
};
type IntroExample = {
    model: any;
    Name: string;
    entity: any;
    op: string | null;
    idF: string | null;
    needs: OptionPairs;
};
type IntroWording = {
    rank: number;
    example: (x: IntroExample) => string;
};
type Wording = {
    errors?: ErrorsWording;
    graphql?: GraphqlWording;
    explanation?: ExplanationWording;
    station?: StationWording;
    intro?: IntroWording;
};
export type { EntityExample, ErrorMembers, ErrorsWording, GraphqlExample, GraphqlWording, StateExample, ExplanationWording, StationWording, IntroExample, IntroWording, Wording, };
