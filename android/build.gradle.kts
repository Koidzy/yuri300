allprojects {
    repositories {
        // Aliyun mirrors first: repo.maven.apache.org reads time out on this
        // network; upstream stays as fallback.
        maven("https://maven.aliyun.com/repository/google")
        maven("https://maven.aliyun.com/repository/gradle-plugin")
        maven("https://maven.aliyun.com/repository/public")
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)

    // Kotlin's relocatable incremental cache cannot relativize C:/ Pub sources
    // against an E:/ project. Keep incremental compilation for same-root builds.
    // https://youtrack.jetbrains.com/issue/KT-65155
    if (System.getProperty("os.name").startsWith("Windows") &&
        projectDir.toPath().root != rootProject.projectDir.toPath().root
    ) {
        extensions.extraProperties.set("kotlin.incremental", "false")
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
