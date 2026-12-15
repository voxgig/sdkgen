import type { LanguagePackage, PackageInput } from '../helpers/language';
declare function goModule(model: any, target: string): string;
declare function goVersion(model: any, target: string, fallback?: string): string;
declare function goPackageIdent(model: any, target: string): string;
declare function formedName(lang: string, x: PackageInput): string;
declare function ecoPackageName(model: any, eco: string): string | undefined;
declare function projectName(slug: string): string;
declare function zigName(raw: string): string;
declare function mavenGroup(origin: string): string;
declare function legacyPackage(name: string): LanguagePackage;
declare function legacyProjectPackages(model: any): {
    jvm: string;
    py: string;
};
export { goModule, goVersion, goPackageIdent, projectName, zigName, mavenGroup, formedName, ecoPackageName, legacyPackage, legacyProjectPackages, };
