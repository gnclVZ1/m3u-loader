package app.m3uloader

import android.app.Application
import app.m3uloader.data.Repository
import app.m3uloader.ui.LogoLoader

class LoaderApp : Application() {
    lateinit var repo: Repository; private set
    lateinit var logos: LogoLoader; private set

    override fun onCreate() {
        super.onCreate()
        repo = Repository(this)
        logos = LogoLoader(this)
        repo.load()
    }
}
